# ADR 0043: Which containers may use the models without a key

Status: accepted. Extends [ADR 0011](0011-host-loopback-access.md) and the decision on Docker Model Runner compatibility.

## Context

Docker's samples reach local models in two ways. Compose `models:` gives a service an address and a model name; Noodle puts a key in that address, so this works. Older samples and many guides call `http://model-runner.docker.internal` with no key. On Docker Desktop every container may do that. On Noodle the name did not exist.

A model costs memory and battery and can be slow for everybody else, and what it is asked is private. So "every container" is too many. But a key in the address is exactly what those projects do not have.

## Decision

**The name.** Every container with a network gets `model-runner.docker.internal`. It points at an address of its own inside the VM, `192.0.2.80`, ports 80 and 12434 (Docker's two). Only the Model Runner API answers there, never another service of the Mac. `extra_hosts: model-runner.docker.internal:host-gateway`, which Docker's guide for Linux asks for, gets the same address.

**Who is asking.** The VM's relay tells the Mac the network address the connection came from, as the kernel saw it, before any byte the container wrote. Noodle looks up the running container that has that address. Nothing the container sends counts: no header, no name.

**Who may.** A container may use the models without a key when its Compose project (name and folder) may:

1. The project asked: one of its containers was created with Noodle's keyed address in its settings. Compose puts it there for `models:`. The key is random, so neither an image nor a guess can produce it, and whoever has it can use the models anyway.
2. Or the person allowed the project on the Connections page.

The project comes from the labels in the request that created the container. Labels in the image do not count, because an image could name somebody else's project.

**Everybody else** gets 403 and one plain sentence: which project asked, and where to allow it (Models > Connections), or to add `models:`. A refused project shows up on that page, so allowing it is one click. A container without a project is told to use the keyed address from that page.

**What it allows** is what the key allows a container today: ask a model, list models. Never load settings, pull, remove or unload.

**Cases that need an answer**

- *Another container's network.* `--network container:X` shares X's address, so the Mac cannot tell the two apart. Every running container in that network namespace must be allowed, or none is.
- *A container on the network of an allowed project* has an address of its own and is judged by its own project. One with raw network access could forge a neighbour's address on that shared network. It would gain questions to a model, nothing more. Accepted.
- *The agent sandbox.* The agent sits on an internal network with no way to the address. Its proxy is not in a project, is refused without the key, and passes on only the hosts it was told to. The sandbox gains nothing, and a check holds it to that.
- *`--network host` and build steps* come from the VM itself, so nobody can be named. Refused, with the same kind of answer.
- *Privileged containers* run in their own VM without the relay ([ADR 0011](0011-host-loopback-access.md)) and do not get the name. The keyed address works there.
- *`"host_loopback": false`* turns the relay off, so the name is not given out either.

**Taking it back** counts from the next request, also for running containers and also for the keyed address. An answer that is being written is finished. The project stays refused, `models:` or not, until the person allows it again. Some callers with the key cannot be named: privileged containers, and containers on the host network. While a refused project has a container that could be the one asking, all of those callers are refused and told why. That includes privileged containers of other projects while a refused project's container that holds the key still runs.

**What the samples need besides**

- `/engines/llama.cpp/v1/...` works. It names Docker's engine; Noodle answers with the engine the model needs.
- `context_size` loads the model with at least that much room, or says the most Noodle gives that model on this Mac. Noodle does not go above its usual size, for example 32768 tokens. The size is remembered until the engine restarts.
- `runtime_flags` are options of Docker's engine. `--no-prefill-assistant`, which Docker's samples set, is accepted. Any other flag is refused by name.
- Compose drops the text of a failed `docker model pull` or `configure` and prints "exit status 1". Noodle links its Compose through a two-line script that keeps a copy of the error output open, and the model plugin prints its reason there. With another Compose the reason goes to the terminal, if there is one.

## Not chosen

- **Every container, as Docker Desktop does.** Any image anyone tries could use the models unseen.
- **One key per project.** Compose asks the plugin for one address and does not say for which project.
- **Ask in a dialog when a project first calls.** The container waits or fails meanwhile, and there may be no app open.
- **Trust the project label alone.** An image can carry it.
