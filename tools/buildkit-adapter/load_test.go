package main

import (
	"archive/tar"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	control "github.com/moby/buildkit/api/services/control"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func put(t *testing.T, dir string, value any) string {
	t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, digestOf(data)[7:]), data, 0600); err != nil {
		t.Fatal(err)
	}
	return digestOf(data)
}

// A build for several platforms arrives as an index. Each platform becomes one image of the archive, and the
// record of how it was built (platform "unknown") does not.
func TestArchiveHoldsEveryPlatformOfAnIndex(t *testing.T) {
	tg := &exportTarget{dir: t.TempDir()}
	shared := put(t, tg.dir, "layer both platforms share")
	var configs []string
	var manifests []map[string]any
	for _, arch := range []string{"amd64", "arm64", "unknown"} {
		config := put(t, tg.dir, map[string]string{"architecture": arch})
		manifest := put(t, tg.dir, map[string]any{"config": map[string]string{"digest": config}, "layers": []map[string]string{{"digest": shared}}})
		system := "linux"
		if arch == "unknown" {
			system = arch
		} else {
			configs = append(configs, config)
		}
		manifests = append(manifests, map[string]any{"digest": manifest, "platform": map[string]string{"os": system, "architecture": arch}})
	}
	index := put(t, tg.dir, map[string]any{"manifests": manifests})
	out := filepath.Join(t.TempDir(), "image.tar")
	if err := os.WriteFile(out, nil, 0600); err != nil {
		t.Fatal(err)
	}
	got, err := tg.archive(out, index, nil)
	if err != nil || !slices.Equal(got, configs) {
		t.Fatalf("configs %v, want %v: %v", got, configs, err)
	}
	f, err := os.Open(out)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	var items []struct {
		Config string
		Layers []string
	}
	names := map[string]int{}
	tr := tar.NewReader(f)
	for h, err := tr.Next(); err == nil; h, err = tr.Next() {
		names[h.Name]++
		if h.Name == "manifest.json" {
			data, _ := io.ReadAll(tr)
			if err := json.Unmarshal(data, &items); err != nil {
				t.Fatal(err)
			}
		}
	}
	if len(items) != 2 || len(items[1].Layers) != 1 || names["blobs/sha256/"+shared[7:]] != 1 {
		t.Fatalf("items %+v, entries %v", items, names)
	}
}

func TestLoadRewritesTheExport(t *testing.T) {
	solve := func(attrs map[string]string, exports ...map[string]string) (*control.SolveRequest, *imageLoad, error) {
		req := &control.SolveRequest{Session: "s", FrontendAttrs: attrs}
		for _, e := range exports {
			req.Exporters = append(req.Exporters, &control.Exporter{Type: "moby", Attrs: e})
		}
		load, err := (&adapter{tmp: t.TempDir()}).prepareLoad(req)
		return req, load, err
	}
	req, load, err := solve(map[string]string{"attest:provenance": "mode=min,inline-only=true"}, map[string]string{"name": "a:1,b:2", "prefer-image-digest": "true"})
	if err != nil || req.Exporters[0].Type != "docker" || load.push || !slices.Equal(load.tags, []string{"a:1", "b:2"}) || len(req.FrontendAttrs) != 0 {
		t.Fatalf("%+v %+v %v", req, load, err)
	}
	load.close()
	if _, err := os.Stat(load.archive); !os.IsNotExist(err) {
		t.Fatal("archive left behind")
	}
	req, load, err = solve(map[string]string{"platform": "linux/amd64,linux/arm64"}, map[string]string{"name": "a", "push": "true"})
	if err != nil || req.Exporters[0].Type != "oci" || !load.push || req.Exporters[0].Attrs["push"] != "" {
		t.Fatalf("%+v %+v %v", req, load, err)
	}
	if _, _, err = solve(map[string]string{"attest:sbom": ""}, map[string]string{}); status.Code(err) != codes.Unimplemented {
		t.Fatalf("asked-for attestation: %v", err)
	}
	if _, _, err = solve(nil, map[string]string{}, map[string]string{}); status.Code(err) != codes.Unimplemented {
		t.Fatalf("two loads: %v", err)
	}
	if _, load, err = solve(nil, map[string]string{}, map[string]string{"push": "maybe"}); status.Code(err) != codes.InvalidArgument || load != nil {
		t.Fatalf("bad push value: %v", err)
	}
	if req, load, err = solve(map[string]string{"attest:sbom": ""}); err != nil || load != nil || len(req.FrontendAttrs) != 1 {
		t.Fatalf("a build that loads nothing is left alone: %v", err)
	}
}

func TestPushResult(t *testing.T) {
	ok := `{"status":"Preparing","id":"a"}` + "\r\n" + `{"status":"1: digest: sha256:abc size: 12"}`
	if digest, err := pushResult(strings.NewReader(ok), "r:1"); err != nil || digest != "sha256:abc" {
		t.Fatalf("%q %v", digest, err)
	}
	for _, bad := range []string{`{"error":"denied","errorDetail":{"message":"denied"}}`, `{"status":"Preparing"}`, `{"status":`} {
		if _, err := pushResult(strings.NewReader(bad), "r:1"); err == nil {
			t.Fatalf("%s passed", bad)
		}
	}
}

func TestRegistryHost(t *testing.T) {
	for name, want := range map[string]string{
		"docker.io/library/a": "registry-1.docker.io", "a": "registry-1.docker.io", "me/a": "registry-1.docker.io",
		"ghcr.io/me/a": "ghcr.io", "127.0.0.1:5000/a": "127.0.0.1:5000", "localhost/a": "localhost",
	} {
		if got := registryHost(name); got != want {
			t.Errorf("%s: %s, want %s", name, got, want)
		}
	}
}
