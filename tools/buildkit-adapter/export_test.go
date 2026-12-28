package main

import (
	"archive/tar"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"testing"

	contentapi "github.com/containerd/containerd/api/services/content/v1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// fakeStream replays requests and records responses, as BuildKit's proxy writer would see them.
type fakeStream struct {
	grpc.ServerStream
	in  []*contentapi.WriteContentRequest
	out []*contentapi.WriteContentResponse
}

func (f *fakeStream) Context() context.Context { return context.Background() }
func (f *fakeStream) RecvMsg(m any) error {
	if len(f.in) == 0 {
		return io.EOF
	}
	r, in := m.(*contentapi.WriteContentRequest), f.in[0]
	r.Action, r.Ref, r.Total, r.Expected, r.Offset, r.Data = in.Action, in.Ref, in.Total, in.Expected, in.Offset, in.Data
	f.in = f.in[1:]
	return nil
}
func (f *fakeStream) SendMsg(m any) error {
	f.out = append(f.out, m.(*contentapi.WriteContentResponse))
	return nil
}

func digestOf(b []byte) string { s := sha256.Sum256(b); return "sha256:" + hex.EncodeToString(s[:]) }

// The Mac answers blob lookups: 200 only for digests in `have`, as noodled does for a build's resolved bases.
func macWith(t *testing.T, have map[string]int) *http.Client {
	dir, err := os.MkdirTemp("/tmp", "bk-test-") // short: Darwin's 104-byte socket path limit
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	sock := filepath.Join(dir, "d.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		d, _ := filepath.Rel("/noodle/buildkit/blob", r.URL.Path)
		size, ok := have[d]
		if !ok {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("X-Noodle-Blob-Size", strconv.Itoa(size))
	}))
	return &http.Client{Transport: &http.Transport{DialContext: func(context.Context, string, string) (net.Conn, error) {
		return net.Dial("unix", sock)
	}}}
}

func write(a *adapter, tg *exportTarget, data []byte, expected string) (*fakeStream, error) {
	s := &fakeStream{in: []*contentapi.WriteContentRequest{
		{Action: contentapi.WriteAction_STAT, Ref: "r", Total: int64(len(data)), Expected: expected},
		{Action: contentapi.WriteAction_WRITE, Data: data},
		{Action: contentapi.WriteAction_COMMIT, Total: int64(len(data)), Expected: expected},
	}}
	return s, a.write(tg, s)
}

func TestExportSkipsMacBlobsAndVerifiesTheRest(t *testing.T) {
	base := []byte("base layer the Mac holds")
	layer := []byte("new layer")
	a := &adapter{docker: macWith(t, map[string]int{digestOf(base): len(base)})}
	tg := &exportTarget{dir: t.TempDir()}

	if _, err := write(a, tg, base, digestOf(base)); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("base blob: %v, want AlreadyExists", err)
	}
	if _, err := write(a, tg, []byte("other bytes"), digestOf(layer)); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("wrong bytes: %v, want FailedPrecondition", err)
	}
	s, err := write(a, tg, layer, digestOf(layer))
	if err != nil || s.out[len(s.out)-1].Digest != digestOf(layer) {
		t.Fatalf("new layer: %v %+v", err, s.out)
	}
	if _, err := write(a, tg, layer, digestOf(layer)); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("second copy: %v, want AlreadyExists", err)
	}

	config := []byte(`{"rootfs":{}}`)
	manifest, _ := json.Marshal(map[string]any{"config": map[string]string{"digest": digestOf(config)},
		"layers": []map[string]string{{"digest": digestOf(base)}, {"digest": digestOf(layer)}}})
	for _, b := range [][]byte{config, manifest} {
		if _, err := write(a, tg, b, digestOf(b)); err != nil {
			t.Fatal(err)
		}
	}
	out := filepath.Join(t.TempDir(), "image.tar")
	if err := os.WriteFile(out, nil, 0600); err != nil {
		t.Fatal(err)
	}
	configs, err := tg.archive(out, digestOf(manifest), nil)
	if err != nil || !slices.Equal(configs, []string{digestOf(config)}) {
		t.Fatalf("configs %v: %v", configs, err)
	}
	f, _ := os.Open(out)
	defer f.Close()
	names := map[string]bool{}
	tr := tar.NewReader(f)
	for h, err := tr.Next(); err == nil; h, err = tr.Next() {
		names[h.Name] = true
	}
	if !names["manifest.json"] || !names[entryName(config)] || !names[entryName(layer)] || names[entryName(base)] {
		t.Fatalf("archive entries %v: want manifest, config and the new layer only", names)
	}
	if _, err := tg.archive(out, digestOf(layer), nil); err == nil {
		t.Fatal("archive accepted a layer as the image manifest")
	}
}

func entryName(b []byte) string { return "blobs/sha256/" + digestOf(b)[7:] }

// A build that changes nothing reuses its base's config, which BuildKit never sends because the Mac holds it.
func TestArchiveFetchesAConfigTheMacAlreadyHolds(t *testing.T) {
	config := []byte(`{"rootfs":{}}`)
	manifest, _ := json.Marshal(map[string]any{"config": map[string]string{"digest": digestOf(config)}, "layers": []map[string]string{}})
	out := filepath.Join(t.TempDir(), "image.tar")
	if err := os.WriteFile(out, nil, 0600); err != nil {
		t.Fatal(err)
	}
	held := func(d string) ([]byte, error) {
		for _, b := range [][]byte{config, manifest} {
			if d == digestOf(b) {
				return b, nil
			}
		}
		return nil, errors.New("not held")
	}
	tg := &exportTarget{dir: t.TempDir()}
	if _, err := tg.archive(out, digestOf(manifest), held); err != nil {
		t.Fatal(err)
	}
	f, _ := os.Open(out)
	defer f.Close()
	names := map[string]bool{}
	tr := tar.NewReader(f)
	for h, err := tr.Next(); err == nil; h, err = tr.Next() {
		names[h.Name] = true
	}
	if !names["manifest.json"] || !names[entryName(config)] {
		t.Fatalf("archive entries %v: want manifest and config", names)
	}
	wrong := func(string) ([]byte, error) { return []byte("other bytes"), nil }
	if _, err := (&exportTarget{dir: t.TempDir()}).archive(out, digestOf(manifest), wrong); err == nil {
		t.Fatal("archive accepted bytes that do not match the digest")
	}
}
