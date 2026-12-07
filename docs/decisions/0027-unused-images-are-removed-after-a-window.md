# ADR 0027: Unused images can be removed after a set number of days

Status: accepted. The default (off) is open to change.

## Context

ADR 0026 returns freed blocks to the Mac, but nothing frees them: images pile up until someone prunes. The owner asked for the equivalent of `docker image prune -a --filter until=168h` on a schedule, built into Noodle, not a launchd job. Images only; volumes, including runner cache volumes, stay.

`until` filters on the image's creation time. A 1.35 GB runner image built months ago and used every day would be removed and pulled again each time. The window has to count from the last use.

## Decision

- **Setting.** `image_prune_days` in `vm.json`. nil or 0 is off, which is the default. `noodle disk autoprune 7` turns it on, `noodle disk autoprune off` turns it off, and no argument shows it. The engine reads the file at each check, so a change needs no restart.
- **Last use.** The engine stamps an image whenever a container is created from it or removed, when a build names it in `FROM`, and BuildKit's own image at each build. The stamps live in `state.json` (`imageLastUsed`) and ride the save that `create` already schedules, so the `run --rm` path gains one dictionary write and no I/O.
- **The check.** At most once per 24 hours, in the quiet window about 20 seconds after the last API call (ADR 0021), right before the disk trim. No timer of its own, so no idle wakeups; a Mac that makes no Docker calls runs no check and uses no image.
- **Rule.** An image with any container, running or stopped, is stamped now. An image the check has never seen is stamped now (this covers pulls, builds, loads and every image present when the setting is first turned on). Any other image is removed once its stamp is `image_prune_days` old. The BuildKit provider image is never removed. Removal goes through the same path as `docker image prune -a`, narrowed to those images.

## Consequences

- Nothing is removed in the first `image_prune_days` after turning it on. A pulled image that is never run goes up to one day later than the window, because its clock starts at the first check that sees it.
- An image that is only copied with `docker save` or pushed is not "used" by this rule and is removed after the window.
- While the check removes images, a `docker run` in the same instant gets the existing "an image is being removed; try again" conflict. That window is the guest's layer removal, and it now opens without anyone having typed a prune.
- The check leaves half-finished downloads alone, so an interrupted pull can still resume.
- A removed image costs a pull, and offline that pull fails. That is why the default is off.
- `tests/image-autoprune.sh`: with the setting at 7, stamps moved back 8 days and one image run today, the unused image is gone after the next quiet window, the used one and a volume are intact, and neither image is removed while fresh. `ImageAutoPruneTests` covers the rule, the setting and the once-a-day guard.
- The app has no switch for it yet.

## Alternatives considered

1. **A launchd agent running `docker image prune`.** Offered and declined by the owner. It also wakes on a clock, and can only use creation time.
2. **Creation time (`until`).** Removes old images in daily use.
3. **Last use, checked in the quiet window.** Chosen.
4. **On by default at 7 days.** Deletes data nobody asked Noodle to delete, and surprises people who work offline. Worth revisiting with a first-run notice.
5. **A fixed daily timer.** Breaks the no-idle-wakeups target for no gain: without activity no image changes state.
