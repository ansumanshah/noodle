package main

// `docker build` ends with the image in Noodle, and with --push in a registry too. buildx leaves both to the
// builder, so the adapter turns its "moby" export into one BuildKit has, hands the result to noodled and asks
// noodled to push. The Mac pushes: the guest never sees a registry credential.

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	control "github.com/moby/buildkit/api/services/control"
	"github.com/moby/buildkit/session/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type imageLoad struct {
	archive string
	target  *exportTarget
	tags    []string
	push    bool
	close   func()
}

// prepareLoad rewrites the solve's image export, if it has one, to write into this session's export store.
func (a *adapter) prepareLoad(req *control.SolveRequest) (load *imageLoad, err error) {
	defer func() {
		if err != nil && load != nil {
			load.close()
			load = nil
		}
	}()
	for _, e := range req.Exporters {
		if e.Type != "moby" {
			continue
		}
		push := false
		if v := e.Attrs["push"]; v != "" {
			if push, err = strconv.ParseBool(v); err != nil {
				return load, status.Error(codes.InvalidArgument, "invalid image push option")
			}
		}
		if load != nil {
			return load, status.Error(codes.Unimplemented, "a build can load only one image into Noodle; give the image several tags instead")
		}
		if err = dropDefaultAttestations(req.FrontendAttrs); err != nil {
			return load, err
		}
		if load, err = a.newLoad(req.Session); err != nil {
			return nil, err
		}
		load.push = push
		if name := e.Attrs["name"]; name != "" {
			load.tags = strings.Split(name, ",")
		}
		// Content-store export: BuildKit skips blobs the Mac already holds instead of re-sending base layers.
		// Only the OCI exporter writes an index of several platforms.
		e.Type = "docker"
		if severalPlatforms(req.FrontendAttrs) {
			e.Type = "oci"
		}
		if e.Attrs == nil {
			e.Attrs = map[string]string{}
		}
		e.Attrs["tar"] = "false"
		for _, key := range []string{"prefer-image-digest", "push", "unpack"} {
			delete(e.Attrs, key)
		}
	}
	return load, nil
}

func severalPlatforms(attrs map[string]string) bool {
	multi, _ := strconv.ParseBool(attrs["multi-platform"])
	return multi || strings.Contains(attrs["platform"], ",")
}

// dropDefaultAttestations removes the provenance record buildx adds to every build. Noodle stores images, not the
// records beside them, so one the user asked for is refused instead of lost.
func dropDefaultAttestations(attrs map[string]string) error {
	for key, value := range attrs {
		if !strings.HasPrefix(key, "attest:") {
			continue
		}
		if !slices.Contains(strings.Split(value, ","), "inline-only=true") {
			return status.Errorf(codes.Unimplemented, "Noodle cannot store the %s record of an image. Build without it, or write it to a file with --output type=oci,dest=image.tar",
				strings.TrimPrefix(key, "attest:"))
		}
		delete(attrs, key)
	}
	return nil
}

func (a *adapter) newLoad(session string) (*imageLoad, error) {
	f, err := os.CreateTemp(a.tmp, "image-*.tar")
	if err != nil {
		return nil, err
	}
	if err := f.Close(); err != nil {
		os.Remove(f.Name())
		return nil, err
	}
	dir, err := os.MkdirTemp(a.tmp, "export-")
	if err != nil {
		os.Remove(f.Name())
		return nil, err
	}
	target := &exportTarget{dir: dir}
	if _, busy := a.exports.LoadOrStore(session, target); busy {
		os.Remove(f.Name())
		os.RemoveAll(dir)
		return nil, status.Error(codes.ResourceExhausted, "image exporter is already active in this session")
	}
	return &imageLoad{archive: f.Name(), target: target, close: func() {
		a.exports.Delete(session)
		os.RemoveAll(dir)
		os.Remove(f.Name())
	}}, nil
}

// finishLoad imports what was exported, pushes it when asked, and reports the image under the ID Noodle gives it.
func (a *adapter) finishLoad(ctx context.Context, load *imageLoad, session *sessionState, response map[string]string) error {
	// Manifests and configs are small; the cap keeps a wrong digest from pulling a layer into memory.
	fetch := func(d string) ([]byte, error) {
		data, size, err := a.blob(ctx, d, 0, 4<<20)
		if err == nil && size != int64(len(data)) {
			err = status.Error(codes.FailedPrecondition, "blob "+d+" is too large for an image manifest or config")
		}
		return data, err
	}
	configs, err := load.target.archive(load.archive, response["containerimage.digest"], fetch)
	if err != nil {
		return err
	}
	if want := response["containerimage.config.digest"]; want != "" && !slices.Contains(configs, want) {
		return status.Error(codes.FailedPrecondition, "exported manifest does not match the image config")
	}
	payload, err := json.Marshal(struct {
		File    string
		Digests []string
		Tags    []string
	}{filepath.Base(load.archive), configs, load.tags})
	if err != nil {
		return err
	}
	reply, err := a.noodle(ctx, "POST", "noodle/buildkit/import", payload)
	if err != nil {
		return err
	}
	defer reply.Body.Close()
	if reply.StatusCode != http.StatusOK {
		return failure(reply)
	}
	var loaded struct{ ID string }
	if err = json.NewDecoder(io.LimitReader(reply.Body, 1024)).Decode(&loaded); err != nil || !slices.Contains(configs, loaded.ID) {
		return status.Error(codes.FailedPrecondition, "loaded image digest mismatch")
	}
	// buildx prints one of these two as the image ID, and Noodle finds an image by its config digest.
	response["containerimage.config.digest"] = loaded.ID
	response["containerimage.digest"] = loaded.ID
	delete(response, "containerimage.descriptor")
	if !load.push {
		return nil
	}
	if len(load.tags) == 0 {
		return status.Error(codes.InvalidArgument, "tag is needed when pushing to registry")
	}
	for i, tag := range load.tags {
		digest, err := a.pushTag(ctx, session, tag)
		if err != nil {
			return err
		}
		if i == 0 && digest != "" {
			response["containerimage.digest"] = digest
		}
	}
	return nil
}

// pushTag has noodled push one tag, signed in as the client is, and returns the pushed digest.
func (a *adapter) pushTag(ctx context.Context, session *sessionState, tag string) (string, error) {
	name, version := tag, "latest"
	if i := strings.LastIndex(tag, ":"); i > strings.LastIndex(tag, "/") {
		name, version = tag[:i], tag[i+1:]
	}
	request, err := http.NewRequestWithContext(ctx, "POST", "http://noodle/images/"+name+"/push?tag="+url.QueryEscape(version), nil)
	if err != nil {
		return "", err
	}
	header, err := registryAuth(ctx, session, name)
	if err != nil {
		return "", err
	}
	if header != "" {
		request.Header.Set("X-Registry-Auth", header)
	}
	reply, err := a.docker.Do(request)
	if err != nil {
		return "", err
	}
	defer reply.Body.Close()
	if reply.StatusCode != http.StatusOK {
		return "", failure(reply)
	}
	return pushResult(reply.Body, tag)
}

// pushResult reads noodled's progress lines to the end: a failed push reports its error in the last one.
func pushResult(body io.Reader, tag string) (digest string, err error) {
	lines := json.NewDecoder(body)
	for {
		var line struct{ Status, Error string }
		if err := lines.Decode(&line); errors.Is(err, io.EOF) {
			break
		} else if err != nil {
			return "", status.Errorf(codes.Internal, "push of %s was cut off: %v", tag, err)
		}
		if line.Error != "" {
			return "", status.Errorf(codes.Unknown, "failed to push %s: %s", tag, line.Error)
		}
		if _, rest, ok := strings.Cut(line.Status, ": digest: "); ok {
			digest, _, _ = strings.Cut(rest, " ")
		}
	}
	if digest == "" {
		return "", status.Errorf(codes.Internal, "push of %s ended without a digest", tag)
	}
	return digest, nil
}

// registryAuth asks the docker client for its sign-in to the image's registry. "" when it has none.
func registryAuth(ctx context.Context, session *sessionState, name string) (string, error) {
	if session == nil {
		return "", nil
	}
	session.mu.Lock()
	client := session.client
	session.mu.Unlock()
	if client == nil {
		return "", nil
	}
	reply, err := auth.NewAuthClient(client).Credentials(outgoing(ctx), &auth.CredentialsRequest{Host: registryHost(name)})
	if status.Code(err) == codes.Unimplemented {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if reply.Username == "" && reply.Secret == "" {
		return "", nil
	}
	// The password must never reach the saved build log.
	if err := session.secrets.remember(reply.Secret); err != nil {
		return "", err
	}
	login := map[string]string{"username": reply.Username, "password": reply.Secret}
	if reply.Username == "" {
		login = map[string]string{"identitytoken": reply.Secret}
	}
	var out bytes.Buffer
	if err := json.NewEncoder(&out).Encode(login); err != nil {
		return "", err
	}
	return base64.URLEncoding.EncodeToString(out.Bytes()), nil
}

// registryHost is the host part of a normalized image name, as the docker client keys its sign-ins.
func registryHost(name string) string {
	host, _, found := strings.Cut(name, "/")
	if !found || host == "docker.io" || (!strings.ContainsAny(host, ".:") && host != "localhost") {
		return "registry-1.docker.io"
	}
	return host
}
