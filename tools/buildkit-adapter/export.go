package main

// The image exporter writes into the session's "export" content store instead of streaming a docker-save tar.
// BuildKit asks before each blob; a base blob the Mac already holds for this build is answered "already exists",
// so only the new layers, config and manifest cross. The adapter then packs those into a docker-save archive whose
// manifest names every layer, and noodled fills the skipped ones from its own store.

import (
	"archive/tar"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"

	contentapi "github.com/containerd/containerd/api/services/content/v1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const (
	contentWrite = "/containerd.services.content.v1.Content/Write"
	exportStore  = "export" // BuildKit's sessioncontent.NewCallerStore(caller, "export")
	exportMax    = 4 << 30
)

type exportTarget struct {
	dir   string
	mu    sync.Mutex
	total int64
}

func validDigest(d string) (string, bool) {
	hexPart, ok := strings.CutPrefix(d, "sha256:")
	if !ok || len(hexPart) != 64 || strings.IndexFunc(hexPart, func(c rune) bool { return !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') }) != -1 {
		return "", false
	}
	return hexPart, true
}

func (t *exportTarget) has(hexPart string) bool {
	_, err := os.Stat(filepath.Join(t.dir, hexPart))
	return err == nil
}

// write serves one containerd content Write stream: STAT, WRITE..., COMMIT, verified against the expected digest.
func (a *adapter) write(t *exportTarget, s grpc.ServerStream) error {
	var req contentapi.WriteContentRequest
	if err := s.RecvMsg(&req); err != nil {
		return err
	}
	hexPart, ok := validDigest(req.Expected)
	if req.Action != contentapi.WriteAction_STAT || !ok || req.Total < 0 {
		return status.Error(codes.InvalidArgument, "export writes need an expected sha256 digest")
	}
	if t.has(hexPart) {
		return status.Error(codes.AlreadyExists, req.Expected)
	}
	if _, size, err := a.blob(s.Context(), req.Expected, 0, 0); err == nil && size == req.Total {
		return status.Error(codes.AlreadyExists, req.Expected)
	}
	f, err := os.CreateTemp(t.dir, "partial-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	h := sha256.New()
	var offset int64
	if err := s.SendMsg(&contentapi.WriteContentResponse{Action: contentapi.WriteAction_STAT, Total: req.Total}); err != nil {
		return err
	}
	for {
		req.Reset()
		if err := s.RecvMsg(&req); err != nil {
			if errors.Is(err, io.EOF) {
				return status.Error(codes.Aborted, "export write ended before commit")
			}
			return err
		}
		switch req.Action {
		case contentapi.WriteAction_STAT:
		case contentapi.WriteAction_WRITE:
			if req.Offset != offset {
				return status.Error(codes.InvalidArgument, "export writes must be sequential")
			}
			t.mu.Lock()
			t.total += int64(len(req.Data))
			over := t.total > exportMax
			t.mu.Unlock()
			if over {
				return status.Error(codes.ResourceExhausted, "image export exceeds 4 GiB")
			}
			if _, err := f.Write(req.Data); err != nil {
				return err
			}
			h.Write(req.Data)
			offset += int64(len(req.Data))
		case contentapi.WriteAction_COMMIT:
			actual := hex.EncodeToString(h.Sum(nil))
			if actual != hexPart || (req.Expected != "" && req.Expected != "sha256:"+hexPart) || (req.Total != 0 && req.Total != offset) {
				return status.Error(codes.FailedPrecondition, "export blob does not match its digest")
			}
			if err := f.Close(); err != nil {
				return err
			}
			if err := os.Rename(f.Name(), filepath.Join(t.dir, hexPart)); err != nil {
				return err
			}
			return s.SendMsg(&contentapi.WriteContentResponse{Action: contentapi.WriteAction_COMMIT, Offset: offset, Total: offset, Digest: "sha256:" + actual})
		default:
			return status.Error(codes.InvalidArgument, "unsupported export write action")
		}
		if err := s.SendMsg(&contentapi.WriteContentResponse{Action: req.Action, Offset: offset, Total: req.Total}); err != nil {
			return err
		}
	}
}

// ensure puts the manifest or config into the export folder when BuildKit skipped it: a build that changes nothing
// reuses a blob of its base, which the Mac already holds, so it never crossed. fetch reads it back from the Mac.
func (t *exportTarget) ensure(hexPart string, fetch func(digest string) ([]byte, error)) error {
	if t.has(hexPart) || fetch == nil {
		return nil
	}
	data, err := fetch("sha256:" + hexPart)
	if err != nil {
		return err
	}
	if sum := sha256.Sum256(data); hex.EncodeToString(sum[:]) != hexPart {
		return status.Error(codes.DataLoss, "blob sha256:"+hexPart+" from the Mac does not match its digest")
	}
	return os.WriteFile(filepath.Join(t.dir, hexPart), data, 0600)
}

type descriptor struct {
	Digest   string
	Platform *struct{ OS, Architecture string }
}

// archive writes a docker-save tar for the exported image, or for every platform of an exported index, and returns
// the config digests in it. Layers BuildKit skipped are named but absent.
func (t *exportTarget) archive(path, digest string, fetch func(digest string) ([]byte, error)) ([]string, error) {
	var top struct {
		Config    *descriptor
		Manifests []descriptor
	}
	if err := t.read(digest, fetch, &top); err != nil {
		return nil, err
	}
	images := []string{digest}
	if top.Config == nil {
		images = images[:0]
		for _, m := range top.Manifests {
			if m.Platform == nil || m.Platform.OS != "unknown" { // "unknown" marks an attestation, not an image
				images = append(images, m.Digest)
			}
		}
	}
	if len(images) == 0 {
		return nil, status.Error(codes.FailedPrecondition, "worker exported no image")
	}
	entry := func(d string) string { return "blobs/sha256/" + strings.TrimPrefix(d, "sha256:") }
	var configs, files []string
	var items []map[string]any
	add := func(hexPart string) {
		if !slices.Contains(files, hexPart) {
			files = append(files, hexPart)
		}
	}
	for _, image := range images {
		var manifest struct {
			Config descriptor
			Layers []descriptor
		}
		if err := t.read(image, fetch, &manifest); err != nil {
			return nil, err
		}
		chex, ok := validDigest(manifest.Config.Digest)
		if !ok {
			return nil, status.Error(codes.FailedPrecondition, "exported manifest names no image config")
		}
		if err := t.ensure(chex, fetch); err != nil {
			return nil, err
		}
		if slices.Contains(configs, manifest.Config.Digest) {
			continue
		}
		add(chex)
		layers := make([]string, 0, len(manifest.Layers))
		for _, l := range manifest.Layers {
			lhex, ok := validDigest(l.Digest)
			if !ok {
				return nil, status.Error(codes.FailedPrecondition, "exported manifest has an invalid layer digest")
			}
			layers = append(layers, entry(l.Digest))
			if t.has(lhex) {
				add(lhex)
			}
		}
		configs = append(configs, manifest.Config.Digest)
		items = append(items, map[string]any{"Config": entry(manifest.Config.Digest), "RepoTags": []string{}, "Layers": layers})
	}
	index, err := json.Marshal(items)
	if err != nil {
		return nil, err
	}
	out, err := os.OpenFile(path, os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return nil, err
	}
	defer out.Close()
	tw := tar.NewWriter(out)
	for _, hexPart := range files {
		if err := addFile(tw, t.dir, hexPart); err != nil {
			return nil, err
		}
	}
	if err := tw.WriteHeader(&tar.Header{Name: "manifest.json", Mode: 0644, Size: int64(len(index)), Typeflag: tar.TypeReg}); err != nil {
		return nil, err
	}
	if _, err := tw.Write(index); err != nil {
		return nil, err
	}
	if err := tw.Close(); err != nil {
		return nil, err
	}
	return configs, out.Close()
}

// read decodes an exported manifest or index.
func (t *exportTarget) read(digest string, fetch func(digest string) ([]byte, error), into any) error {
	hexPart, ok := validDigest(digest)
	if !ok {
		return status.Error(codes.FailedPrecondition, "worker returned no image digest")
	}
	if err := t.ensure(hexPart, fetch); err != nil {
		return err
	}
	data, err := os.ReadFile(filepath.Join(t.dir, hexPart))
	if err != nil {
		return status.Error(codes.FailedPrecondition, "worker did not export the image manifest")
	}
	if err := json.Unmarshal(data, into); err != nil {
		return status.Error(codes.FailedPrecondition, "worker exported an invalid manifest")
	}
	return nil
}

func addFile(tw *tar.Writer, dir, hexPart string) error {
	f, err := os.Open(filepath.Join(dir, hexPart))
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if err := tw.WriteHeader(&tar.Header{Name: "blobs/sha256/" + hexPart, Mode: 0644, Size: info.Size(), Typeflag: tar.TypeReg}); err != nil {
		return err
	}
	_, err = io.Copy(tw, f)
	return err
}

// exportFor finds the export target of a session's content call, if it is aimed at the export store.
func (a *adapter) exportFor(ctx context.Context, session string) (*exportTarget, bool) {
	if !storeIs(ctx, exportStore) {
		return nil, false
	}
	t, ok := a.exports.Load(session)
	if !ok {
		return nil, false
	}
	return t.(*exportTarget), true
}
