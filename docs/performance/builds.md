# Docker build timings

Historical measurements from 2026-12-12 on a Mac mini with an M4 and 16 GB of memory. The Docker CLI talked to a release build of Noodle in an isolated runtime home. The Linux VM had 2 CPUs and 8 GiB of memory, and used BuildKit v0.35.0.

The Node fixture installed Express, Lodash and Zod with `npm ci --omit=dev`. The Python fixture installed Flask and Requests with `pip install`. Both copied application files after installing dependencies.

- **Native** used plain `docker build` and the Mac-side BuildKit adapter.
- **Classic** used `DOCKER_BUILDKIT=0 docker build`. Noodle sent the build to BuildKit in the guest.
- **Build-pulled** means the first build fetched the base image. **Store-pulled** means an explicit `docker pull` fetched the base before the build.
- Cold builds used `--no-cache` with base images present. Edit runs changed one source line between builds. Unchanged runs rebuilt the same source. Each timed group had one warm-up and five measured runs.

## Results

Times are median wall-clock milliseconds for the Docker CLI command. Each pair shows measurements before and after changing how Noodle resolves base images.

| Workload | Fixture | Native, build-pulled | Native, store-pulled | Classic, build-pulled | Classic, store-pulled |
|---|---|---:|---:|---:|---:|
| No cache | Node | 1562 → 1155 | 1037 → 1155 | 2803 → 1649 | 2793 → 1788 |
| No cache | Python | 3901 → 3810 | 3487 → 3523 | 5051 → 3819 | 5112 → 4090 |
| One-line edit | Node | 672 → 188 | 157 → 171 | 1901 → 687 | 1901 → 740 |
| One-line edit | Python | 561 → 170 | 160 → 183 | 1730 → 424 | 1716 → 484 |
| Unchanged | Node | 647 → 186 | 135 → 149 | 1896 → 689 | 1844 → 724 |
| Unchanged | Python | 539 → 143 | 153 → 160 | 1706 → 406 | 1704 → 425 |

Before the change, an image pulled by a build lived in the guest builder's cache, so the next build re-resolved its registry tag. The host now tries to pull eligible public bases into Noodle's image store, where later builds can reuse them. Both build paths consult the local store. The largest gains came from avoiding registry metadata requests on warm builds. Dependency installation still accounted for much of the uncached build time.

These observations are specific to the tested build and machine. The [public engine benchmark](../../bench/README.md) includes cached, uncached and one-line edit build scenarios with its own fixtures.
