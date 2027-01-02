# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions are date-based: year, month, then the release number in that month.

## [Unreleased]

### Added

- Keep GitHub runner files on another disk: choose a **Runner folder** under Runners, **Caches**, or run `noodle runners folder <folder>`. It holds macOS job folders, GitHub's runner and new Linux caches. Jobs wait while its drive is not connected.

### Fixed

- `noodle agent build` checks that Codex or Claude Code really starts, and tries again when part of the download failed. Before, the sandbox looked ready and the first task crashed.
- Pages, lists and empty screens fade in where they belong. Before, text could slide in from the top left corner, and details that loaded late moved across other text.
- On a nearly full disk, `docker build`, `docker load` and `docker commit` say that the disk is full and how much is free. Before, they blamed a size limit.

## [27.1.2]

### Added

- Click **Mac memory** in the footer to see how much memory Noodle can free, which containers keep the Linux VM awake, and which apps use the most. One click frees it. `noodle memory reclaim --dry-run` shows the same figures.
- On an M3 or newer Mac with 32 GB or more, turn on **Splash** in Settings, **Models**, or with `noodle model splash on`, to read long prompts faster on some big MLX models. Each needs a companion model of 0.8 to 5.5 GB. Apps that need JSON mode, forced tool calls or embeddings should leave it off.
- When part of a model runs on the CPU, **Model usage** and `noodle model status` say how much memory to free to run it all on the GPU.
- The Mac app follows your macOS language in Simplified Chinese, Brazilian Portuguese, Japanese, German and Spanish. The translations are machine made; corrections are welcome.

### Changed

- Every screen of the Mac app is redesigned: one left edge, one list width, main actions first, numbers lined up, and text that stays readable in a small window.
- An open **Compose** project takes the whole page. **Start** and **Stop** show only when they apply.
- A selected row uses the colour of its page: pink in Models, blue in Containers, indigo in Databases, green in Runners.
- OpenFrogNano rewrites files you paste into the chat faster, because it reuses the parts that stay the same. In our test on a 16 GB M4, ten code edits took 68 seconds, down from 120.
- Updated: llama.cpp 1.3.0 (build b13865), mlx-serve 27.1.1 and SwiftTerm 1.99.8. Noodle downloads the new engines the next time you start a model.

### Fixed

- In **Runners**, **Workflows…** opens for the repo you chose. It opened without one, so suggestions and local runs did not work from there.
- In a small window, choosing a table in **Databases** shows the table instead of an empty row panel.
- **Networks** shows how many containers use each network in a small window too.
- `noodle memory reclaim` keeps a model set to never unload, also when another model is loaded beside it.
- `noodle memory reclaim` names what is in the way, such as running containers, instead of only saying there is nothing to free.
- In **Tools**, the selected tool’s buttons and switch stay inside a small window.
- In **Jobs**, a job that ends while the page is open shows its result instead of staying on “Live log”.
- A container finds its own name and network aliases from its first moment. When several started at once, the first lookup could fail, and an agent run could stop with “the proxy container exited before it was ready”.
- In **Jobs**, a search for a runner's name still finds its job after the job ends.
- Ports such as 8080 no longer show as `localhost:8,080` in a container's details and menu.
- A macOS VM you have not installed says **Not set up**.
- `noodle help --json` says that `noodle try` asks before it starts.

## [27.1.1]

### Added

- **For You** refreshes as the coding test finishes each model. The Mac mini queue adds OpenFrogNano 4B and Dory 2.0 4B (Dory needs a separate llama.cpp build).
- The website shows the Models Library and SQL editor in both themes. [Mac mini M4 benchmarks](https://getnoodle.dev/benchmarks/mac-mini-m4-16gb/) separate 2,048-token coding tests from earlier speed runs and include SQLite timings for 100,000 sample orders.
- In **Runners**, see queued GitHub jobs by repository and platform. Matching idle runners get first chance before Noodle starts another.
- In **Jobs**, follow and search live logs from this Mac. **GitHub Runs** shows a job's steps and timings, and a failed job opens at the error when GitHub gives a matching line.
- In **Database chat**, turn on **On this Mac** to ask Apple Intelligence for a count, total or average across one table. Review the calculation before the database runs it. Your question stays on your Mac.
- Search tables by name in **Databases**. Edit suggested questions and follow-ups before sending.
- Copy one row or all rows from **SQL results** with column headings, or save the full result as CSV.
- In **Models**, compare two installed models on the same prompt. They run one at a time. Replies stay out of chat history.
- **For You** recommends models that fit your Mac’s memory budget. Coding picks must solve at least five of six benchmark tasks, including four on the first try.
- **Auto Optimize** previews memory use and chat settings for your goal, then opens a new chat when the model is ready.
- On a 16 GB M4 Mac mini, `bench/daily.py idle` can check one new model and engine combination after 15 minutes without input. Results stay on the Mac until you export them.
- `noodle status` shows **Engine startup** settings. `noodle startup --login` starts the engine at sign-in; `--no-login` turns that off.

- Models on llama.cpp save long prompts to disk, so a chat or coding agent resumes faster after a restart. `noodle model cache` shows the size of saved prompts, and `--clear` deletes them. Settings has the same button.

### Changed

- Updated: Linux 6.18.71, SwiftTerm 1.99.7, GitHub Actions runner 2.339.1, Claude Code 2.1.358 and Codex 0.180.0.
- **Compose** gives a single project the full workspace. Wide diagrams wrap into rows, and cards list dependencies.
- **Keychain** entries for new connections and tools are labeled **Noodle**. Setup explains what Noodle saves and why.

### Fixed

- Resizing a busy terminal no longer crashes the app.
- **GitHub Runs** shows the runs of the repos you follow. It used to stay on “Loading…”.
- Stopping a llama.cpp model no longer cuts it off before it saves the open chat.
- A busy shared folder no longer stalls when many requests arrive at once. The fix comes from Linux 6.18.71.
- **For You** matches MLX coding results to the whole model folder.
- Jobs with the same name and finish time no longer share a log.
- Whole numbers too long for 64 bits keep every digit in query results, copies and CSV files from PostgreSQL, MySQL, MariaDB, SQL Server and ClickHouse.
- Copying database answers escapes text that spreadsheets could interpret as formulas, also when it starts with a quote.
- Updating Noodle in the app also updates the `noodle` command that setup put in `~/.local/bin`. After `brew upgrade`, run `noodle setup`.
- `noodle stop` no longer reports an error when the engine has already ended.
- `brew uninstall --zap` removes the item that starts the engine at login.
- Expanding search no longer hides toolbar buttons. Chat and query controls stay visible in narrow database windows.
- Looking for the command-line tool no longer opens a second copy of Noodle.
- On-demand engine starts check for the data drive before opening the log.

## [26.12.11]

### Added

- **Databases** has its own place in the sidebar. Connect a running database, open a SQLite file or import server addresses from DataGrip and DBeaver. Imported connections need a fresh login. Use a read-only account.
- **Ask and Chat** show where a question goes. Preview the draft, table details and selected common values before sending them to Anthropic’s Claude. Noodle checks Claude’s choices and builds the query. The answer shows what was counted. Chat also shows how long each step took.
- **Database connections** support PostgreSQL, MySQL, MariaDB, SQL Server and Azure SQL, ClickHouse, SQLite, MongoDB, DynamoDB, Elasticsearch, OpenSearch, Redis, S3 and RabbitMQ.
- **Commands and agents** can query databases in Noodle containers. Saved app connections stay private to the app. With `noodle mcp --databases`, rows an agent reads can go to its model. Companies can restrict hosts, cloud AI and database commands through managed settings.
- A model you can talk to: **LFM3 Audio 2B** (`hf.co/LiquidAI/LFM3-Audio-2B-GGUF:Q4_K_M`, 1.40 GB, English only) listens, answers aloud and can call tools, all on this Mac. Apps connect to `/v1/realtime`, with the same events as OpenAI's Realtime API. Its license allows commercial use only under $10 million of yearly revenue, so the app asks before the download, and `noodle model pull` prints it.
- A shell in a container that has none. When an image has no `sh`, Run and Terminal say so and offer **Open Debug Shell**: a small Alpine container beside it, with its processes and its network, and its files in `/proc/1/root`. It is removed when you leave. In Terminal: `noodle debug CONTAINER`, which opens the container's own shell when it has one. The first use downloads about 4 MB.
- Noodle repairs a damaged Linux disk when it starts, instead of failing to start. It repairs a copy, uses it only when the copy checks clean, and keeps the original until the next good start. If the repair did more than tidy up, so files may be missing, the original stays and `noodle doctor` says where it is.
- Settings > Network > **Show Noodle in Finder** keeps Noodle under Locations in Finder, so you can browse container files and volumes, read-only. It comes back at every engine start. Off by default. In Terminal: `noodle finder show on`.
- The usage panel in Models chat shows the prompt cache: how much of the chat the model did not have to read again, about how long that saved when the engine measures it, and for MLX models how much is kept on disk.
- **Undo** for Agent in Models chat. After Apply, one click puts every file back the way it was, and **Apply Again** puts the agent's version back. The clock button beside the Agent switch lists what Agent applied in the last 30 days, in any folder, also after a restart or with Agent off. A file you edited since is left as it is, and the list says so.
- Agent's review warns when a change replaces a file it cannot show, such as a picture or a database, with that file's size, and when the new content cannot be shown.
- Agent in Models chat can run your project's tests: pick Node.js, Python or Go for its container, and give it up to 4 GB of memory. Commands get 5 minutes instead of 60 seconds with a language.
- Linux machines have snapshots: `noodle machine snapshot`, `snapshots` and `restore`. A restore keeps the disk it replaced as `before-restore`, so you can take it back.
- `noodle machine clone` makes a second Linux machine with its own name, machine-id and SSH host keys. It takes almost no disk until the two differ.
- The app does both too: a Linux machine's page has its snapshots, with Restore, New machine from a snapshot and Delete, and a Duplicate button. Both refuse to start with less than 2 GB free on the Mac.
- `noodle agent run <folder> --interactive` opens Claude Code in your terminal inside the agent sandbox. Leave with /exit, then review and apply the patch as usual. It uses an API key or a local model, not a Claude plan. Run `noodle agent build` once after updating.
- `noodle try` in a Compose project: starts a copy on Noodle with free ports and empty volumes, says for each service if it runs the same as on your current engine, and removes the copy. Your containers and files are not touched.
- **Tools** in Models: add MCP servers to your chats and to Agent. Paste the setup from a server's README and Noodle runs it in its own container, with no network and none of your folders until you allow them. Keys go in your Keychain. Each call asks first, and you can always allow a tool for a folder. Servers start when a chat uses them and stop when idle.
- Images you build run in the local Kubernetes cluster without a registry. Noodle copies an image in when you build, tag or load it, and when a pod asks for one that is only on this Mac.
- **Tasks** in Models: give Claude Code a task and it works on a copy of your folder in a container, with a spending limit and a time limit you set. See what it does as it goes, then read the changes before you press Apply. Sites it was refused are listed, with a button to allow each one for that folder. **Undo** takes applied changes out of your folder again, also with `noodle agent undo`. Your Anthropic API key is kept in your Keychain.
- Tasks can use a model on this Mac: pick it under **On This Mac** in New Task. It is free, needs no API key and sends nothing to Anthropic. Small models suit small, clear tasks. In Terminal: `noodle agent run FOLDER --task TEXT --local MODEL`.
- Tasks can use **Codex** with an OpenAI API key: pick a model under **OpenAI** in New Task and set Codex up once. The copy, the limits, the review and Undo are the same. The key is kept in your Keychain, and there is no ChatGPT login. In Terminal: `noodle agent build --codex`, then `OPENAI_API_KEY=… noodle agent run FOLDER --task TEXT --model gpt-6.2-sol`.
- `http://model-runner.docker.internal`, the address in Docker's own model samples, works in containers. A Compose project gets in without a key when its file has `models:` or when you allow it under Models > Connections, where you can also take it back. Everyone else gets an answer that says what to do.
- `context_size` in a Compose file's `models:` makes sure the model has at least that much room, or says the most Noodle gives it on this Mac. The flag `--no-prefill-assistant` from Docker's samples is accepted.
- `docker compose up` says why a model could not be downloaded or set up, instead of only "exit status 1".
- Docker Model Runner also answers Anthropic's Messages API, at `/anthropic/v1/messages`.
- **Approvals** on the Tools page: decide once what chats and Agent may do in a folder. Every tool, folder and command you answered **Always** for is listed, and you can switch it to **Allow**, **Ask** or **Never**. Never wins over the others, also when Agent runs freely, and you can refuse a command such as `git push` before it is ever tried. Chats where you allowed writing earlier ask once more.
- `noodle agent run` ends with the sites the agent was refused and the command that allows each one: `noodle agent allow SITE --project FOLDER`. The list is per project and kept outside it, so an agent cannot add to it.
- Connections has an **Other devices** switch: phones, tablets and other computers on your network can use the models on this Mac, with your key. It shows the address, a code for your phone, and **New Key…**, which cuts off every device that has the old one. Off by default. It used to be only in Settings.
- The model library shows each catalog model's license before you download it. LTX 2.5 video, which has limits on use and a paid license for larger organizations, asks first and links the full text. In Terminal, `noodle model catalog` and `pull` say it too, and `docker model pull` sends you to `noodle model pull` for it.
- Volumes with driver options work, in Compose (`driver_opts`), `docker volume create --opt` and `docker run --mount`: a folder on your Mac (`type: none, o: bind`) or memory (`type: tmpfs`). They used to be accepted and silently replaced by an ordinary empty volume. Options Noodle cannot apply, such as NFS, are now refused. Volumes you already have keep their data, and Docker shows a warning when one ignored its options.
- The first `docker` command starts Noodle when it is not running, for example after a restart of your Mac. Until then nothing stays running after login. If you already use Noodle, this turns on the next time it starts.
- Deleting the app while the engine runs no longer leaves `docker` commands waiting without an answer: when the engine stops, it takes its LaunchAgent out of the way, and puts it back when the app is there again. To remove everything, run `noodle uninstall`.
- Setup links `~/.docker/run/docker.sock` to Noodle when nothing else uses it, for tools that ignore Docker contexts.
- `docker run --group-add`, `--oom-score-adj` and `--pid container:NAME` work, also in Compose (`group_add`, `oom_score_adj`, `pid`). They used to be ignored.
- Run and Compose options Noodle cannot follow are refused by name, and nothing is created. They used to be ignored: `--ipc host`, `--uts host`, `--cgroupns host`, `--userns`, `--runtime`, `--storage-opt`, `--volume-driver`, `--device-cgroup-rule`, disk speed limits per device, real-time CPU limits, custom seccomp and AppArmor profiles, and `systempaths=unconfined`. Containers you already have keep starting, unless they name a group the image does not have or join a container that is not running, which Docker does not start either. `--memory-swappiness`, `--oom-kill-disable`, `--blkio-weight` and log drivers other than `json-file`, `local` and `none` give a warning and the container runs.
- Network options work or are refused by name; they used to be shown and ignored. `host_binding_ipv4` keeps published ports on the address you give, `driver.mtu` sets the packet size, and `gw_priority` picks the network for the default route. Refused: `enable_icc=false`, `enable_ip_masquerade=false`, gateway modes other than `nat`, `link_local_ips`, `interface_name`, and a `gw_priority` that would take the route from the container's first network. Networks you already have keep working, and their address and packet size now apply.
- A misspelled mode in `-v FROM:TO:MODE`, such as `r0` for `ro`, is refused. It used to give a writable folder.
- `docker update --memory-reservation` works, and `annotations` show in `docker inspect`.
- `noodle import` keeps a network's options and its `internal` setting. They used to be lost, so ports could open on every address.
- `docker run --tmpfs` and `--mount type=tmpfs` follow every option, such as `mode`, `uid`, `exec` and `ro`. As in Docker, files in a tmpfs cannot be run unless you add `exec`.
- One tag can hold an image for Intel and ARM. `docker build --platform linux/amd64,linux/arm64` builds both, both stay on this Mac, and `docker push` puts both in the registry under that tag. Pulling one no longer takes the tag from the other.
- `docker build --push` works, with the registry sign-in you already have. Builds can also write files with `--output type=oci` and `type=docker`.

### Fixed

- Images that hold the same layer twice, such as Qdrant's, start. They failed with "overlay mount failed".
- Images with device files in a layer, such as Chainguard's MinIO, download and run.
- When an image cannot be unpacked, the message says why instead of "Broken pipe".
- Space from images, containers and volumes you remove while nothing runs comes back to the Mac within seconds. Before, it stayed in use until the next container started, and `noodle disk reclaim` freed nothing. Space from privileged containers still waits for the next one, or for that command.
- Buttons on white cards look like buttons. In light mode their gray fill was hidden, so Remove, Create and others read as plain text.
- "Running", Start, Stop and warnings are easier to read in light mode.
- A Compose project is green only when all of it runs, and red when a service failed, as on the Overview. Builds shows its times in your own format. Restart and Refresh have their own symbols.
- Containers reach every service on your Mac again. A port Noodle had once used could stay refused after macOS gave the old process number to another program, and the list of such ports only grew.
- A container started with `--network none` that later joined a network lost it at its next restart. It now keeps it. As in Docker, `docker network disconnect none` comes first.
- `docker network connect` says no to a container that shares its network with the Mac's VM or with another container, instead of accepting a network it never joins.
- Removing a stopped container no longer makes another container's name unreachable when that one has taken over its fixed address.
- A container on several networks has its own network as `eth0`, with the default route, instead of the last one that joined. A network it was disconnected from while stopped no longer comes back at the next start.
- Saving a Dockerfile keeps its permissions in a folder that belongs to another group, such as `/tmp`.
- Stopping the set-up of Tasks halfway keeps the Set Up button. The page could forget that it was still to do.
- Tasks: stopping the set-up no longer counts as set up. New Task keeps what you typed when a task cannot start, **Try Again** opens it with the same words, a running task shows its time, and changes show added and removed lines in colour.
- Tasks says in plain words why a task failed and that your folder is as it was. When changes no longer fit, it names the files that are in the way.
- Connections shows the address that reaches your models from inside a container. The address it gave before never worked there.
- Run Image says when the container has already finished, with its logs one click away. Errors about a taken name, an image in use and a mistyped image are in plain words, and no longer cover the list.
- `noodle try` counts the seconds while it works and shows what the health check of an unhealthy service said.
- `docker model list` shows when a model was added, and pulling a model that does not exist says so instead of asking you to sign in.
- Dockerfiles that start with `# syntax=docker/dockerfile:1.2` to `1.5` build.
- When one tag holds an ARM and an Intel image, the Images page shows both: pick a version to see its size, layers and scan, or to run it. Containers on either version are listed, and each container shows the size of its own.
- `noodle machine list` keeps long names and the column headings readable.
- Docker Model Runner works with the engine of the installed app. It started a hidden second copy of the app instead of the `noodle` command, and the request never finished. Tasks on a local model use the same path.
- Docker Model Runner answers requests that arrive at the same moment, one after the other. All but the first used to be refused, which broke coding agents that send several at once.
- Turning Agent off, or on in another chat, asks before it throws away changes you have not applied. Deleting a chat also ends its Agent container.
- `noodle machine stop` signals only the machine's own VM process. With a damaged lock file it could have ended other programs of yours.
- `docker load` says which images it loaded also when its output goes to a file or another command.
- `docker images NAME` lists that name only. It also listed the other names of the same image.
- A build for Intel starts from the Intel version of its base image, also when the ARM version is already on this Mac.
- `noodle agent apply` works for a folder inside a git repository. It said the changes were applied and changed nothing. If you edited the same lines since, it now refuses and never leaves conflict markers in your files.
- `noodle agent build` works from the installed app. The files it builds from were missing there.
- Agent in Models chat: when Apply removes a file the agent deleted, the file goes to the Trash. It used to be removed for good, even when the agent had only moved it into a folder the review does not show, such as `node_modules`.
- Turning Agent off while Apply is copying files now waits for it to finish. A file you deleted yourself as well no longer stays in the review as Deleted.
- Chat no longer guesses the seconds saved by the cache for MLX models. A model that had to reload first could show minutes that were never saved.
- Whether a model fits now counts the memory its chat context takes, for GGUF models whose file says how much. A model that fits only with a smaller context loads with one instead of failing.
- When a GGUF model runs out of memory while loading, Noodle tries again with half the context, down to 4,096 tokens, and the chat says so. It never goes below the "History kept" you set for a chat, or `noodle model serve --min-context`.
- A start no longer hangs when Linux stops while Noodle is connecting to it. If Linux cannot start at all, Noodle says so right away instead of after 45 seconds.
- A running container keeps a bound Mac folder that is moved away and moved back. It used to lose the files until a restart if another container started while the folder was away. This covers moves within one APFS disk.
- A volume mounted inside such a folder, like `node_modules`, is there again too. It used to be silently replaced by the Mac's folder.
- A folder on a drive that was unplugged and plugged back in can be bound again without restarting Noodle.
- Stopping Noodle removes its Finder volume even while a window is open on it, and a volume left by a crash is cleared before the next mount.

## [26.12.10]

### Added

- `noodle workflows suggest` offers edits to a repo's workflow files: move a job to this Mac, fall back to GitHub's runners when the Mac is off, cancel older pull request runs, add a timeout, read-only token permissions and package caching. Each edit is shown as a diff and written only with `--write`. Comments and formatting are kept.
- `noodle workflows check` finds mistakes in workflow files and shell errors in `run:` steps. It fetches actionlint and shellcheck on first use.
- `noodle workflows run` runs a workflow in containers on Noodle, with fake secrets and variables, stand-in or skipped steps for deploys, publishing and cloud logins, and a sample event. `noodle workflows mock init` writes the starter file. The output marks each step real, mocked or skipped.
- **Workflows…** on a repo in Runners > Repos shows the suggestions with Apply, and has Check, Edit Mocks and Run Locally.
- Open a Dockerfile in Noodle to see it with line numbers and colour, beside plain suggestions for a smaller image and faster builds: unpinned or large base images, code copied before dependencies install, package files left behind, missing cache mounts, a missing `.dockerignore`, running as root, secrets in `ARG` or `ENV`, and more. Where a fix is safe, **Review Fix…** shows the change before writing it. **Build** builds the file's folder as `<folder>:dockerfile`, and the build shows in Builds.
- Noodle is listed under Open With for files ending in `.dockerfile` or `.containerfile`, and never becomes their default app on its own. Files named just `Dockerfile` have no extension, so open them with Open With > Other… in Finder, drop them on Noodle in the Dock, or run `noodle open Dockerfile`.
- Settings > Docker > **Open Dockerfiles with Noodle** makes Noodle the default app for `.dockerfile` files, and **Restore Previous App** undoes it.
- `noodle dockerfile check <file>` prints the same suggestions, with `--json` for scripts.
- Other apps can read recent model requests (client, tokens, timing, cache hit) from a local endpoint. No prompt or reply text is kept.
- `docker save` archives now hold an OCI image layout (`oci-layout`, `index.json` and `blobs/sha256/`) beside `manifest.json`, as current Docker writes, so OCI tools can read them. The pulled image keeps its config digest.
- The Linux kernel has Landlock, so tools in containers can sandbox themselves with it.
- Open `http://localhost` in a browser to see what is running: containers grouped by Compose project, with links to their names and published ports. Only browsers on this Mac get it, never containers, other machines or a public link. Set `NOODLE_NAMES_INDEX=0` to turn it off.
- `noodle link CONTAINER --auth PASSCODE` or `--auth USER:PASS` asks visitors for a password, and scripts can send it with `curl -u`.
- `noodle link auth ID` turns a live link's password on, changes it or removes it, keeping the same URL. Settings > Network has the same control on each link.
- The Disk card on the Overview shows what uses Noodle's disk space as one bar: images, containers, volumes, models, unused data and other files, each with its size. When more than 2 GB can be freed it says so, and Clean Up lists what it removes before it frees it. `noodle storage show` prints the same numbers.
- Move Noodle's data folder to another disk, such as an external drive: **Move…** in Settings > Resources, or `noodle storage move <folder>`. Noodle stops, copies and checks the folder, starts from the new place, and only then deletes the old copy. If anything fails, the old folder stays in use. If the disk holding the folder is not connected, Noodle says so and does not start with an empty folder.
- A container with more than one published port shows the first and a `+N`. Click it for the local name and every port, each with **Open in Browser** and **Copy Link**. Ports open on `localhost`, or on the address they are bound to, and over HTTPS when the container port is 443 or 8443.
- Images groups tags of one repository under a single row with its tag count, total size, containers using it and newest Created date. Click the name, or press Right and Left arrow, to show or hide the tags. **List Every Tag** in the toolbar turns grouping off, and the choice is remembered.
- Untagged images show their short ID. Deleting a tag removes only that tag; the image goes with its last tag.
- Press Control-Option-Space in any app to ask the local model from a small floating box. It used to open the Models chat. Follow-ups keep the conversation, Esc hides it, and Command-Return continues it in the Models chat. Change or turn off the shortcut in Settings > Appearance.
- The model library lists models that LM Studio, Ollama and the Hugging Face cache already downloaded, under **On this Mac from other apps**. Start one without downloading it again. Noodle reads it where it is and never changes or deletes it. Ones it cannot load say why.
- **Search a folder** in Models chat: attach a folder of PDFs, Markdown, text or code and ask about it. Answers cite the passages they used as [1], [2], and clicking a citation opens the file (Option-click shows it in Finder). Indexing runs on this Mac with the Qwen 3 Embedding model, offered as a one-click download, shows progress on the folder chip, can be stopped, and skips unchanged files next time. A folder is searched up to 2,000 files and 200 MB; hidden, binary and left-out files are counted on the chip. The folder is never copied.
- **Agent** in Models chat. Turn it on, pick a folder, and the model can run shell commands and read, write and list files in a throwaway Linux container that works on a copy of that folder. It has no network unless you turn on **Internet**, which stays visible while on. You choose what asks first: every command, only writes and network (the default), or nothing. Each step shows its command, output, exit status and time, and Stop ends it at once. When a reply ends you see the changed files as a diff, and **Apply** copies them into your folder (it never commits and never deletes a file outside the list) or **Discard** starts over. Commands stop after 60 seconds, output to the model is cut at 16 KB, and a message gets at most 25 steps; each limit says so when hit. The copy leaves out `.git` and secret-looking files such as `.env` and keys unless you include them, and Noodle refuses your home folder or any folder holding its own data. The review flags files that could run code later, such as hooks and workflows, and you can leave any file out of Apply.

### Changed

- No other container can join the network or processes of one with an egress policy (`dev.getnoodle.egress`, which the agent sandbox uses): `docker run --network container:X` and `--pid container:X` are refused, because the one that joins could remove the policy.
- Images pulled before 26.12.8 now give up their second copy too: after the Linux VM starts, their layers are unpacked once more, and the copy on the Mac is deleted once the VM layer is checked.
- Pushing a pulled image you have not changed sends its original manifest, so its digest stays the same.
- Runners pick up the next job of a run sooner: the helper checks GitHub the moment a job ends, not up to 10 seconds later.
- `noodle agent` uses Claude Opus 5.6 by default, and `--model` also takes Claude Sonnet 5.6. Opus 5.6 needs 30-day data retention on your API organization, unless Anthropic has approved it for zero retention; if requests are refused for that, pass `--model claude-opus-5-5`.
- Updated: BuildKit v0.35.2, k3s v1.37.4, Linux 6.18.70, cloudflared 2026.12.2, Grype 0.124.0, Syft 1.58.0 and Claude Code 2.1.353.
- `docker save` writes only the tags you asked for.

### Fixed

- `docker pull --platform linux` and `docker run --platform linux` use this Mac's CPU instead of asking for an architecture called "linux".
- `docker image prune --filter label=...` and `--filter until=...` remove only the images that match. Before, the filters were ignored, so `prune -a` with a label removed every unused image. A filter key `image prune` does not know, or an `until` it cannot read, is now refused instead of ignored, for `container prune` too, and `until` takes durations such as `1h30m`.
- Filters Docker refuses are refused: `dangling=yes` and other non-boolean values, `ps --filter exited=abc`, `network ls --filter type=` or `scope=` with an unknown value.
- `network ls --filter dangling=true` no longer lists the built-in networks, and `--filter scope=local` works.
- `docker events` filters match Docker's: `container=web` also hides other kinds of events, names match by prefix, `image=alpine` matches any tag, and `event=exec_start` matches each exec.
- The Linux VM could stay awake with nothing running. When a container or build ended on a busy Mac, an older "busy" report could arrive after the newer "idle" one and stick.
- macOS runner jobs now keep SwiftPM and Xcode caches in the job's scratch home. They used the real home before, so a job could hang when a cache there sat on an external drive.
- Adding a capability while dropping ALL gives the container only that capability, and adding ALL while dropping one gives the rest, as Docker does.
- The build worker has its own view of cgroups and mounts, so a build step cannot reach the Linux VM's.
- A Dockerfile that adds nothing to its base image builds instead of failing to export.
- `exec --privileged` joins the container's own cgroup, or fails if it cannot.
- A process killed inside the guest's network setup is reported as a failure, not as success.
- Moving the data folder follows links before it compares folders, refuses disks that are not APFS, and keeps the Docker plugin links working.
- Agent in Models chat never writes into `.git`, whatever its letter case.
- Pinned chats stay when the chat list reaches its limit.
- **Free Memory** and `noodle memory reclaim` work right after a build. For five minutes they said the Linux VM was busy, because the builder was still up.
- `noodle agent apply` writes exactly the patch it reviewed. The review shows hidden characters as text, and points out files that become executable, git hooks, package scripts and editor tasks.
- Linux runner jobs wait when the Linux VM's own disk is nearly full, and `noodle runners status` says how much space is free and how much is needed. They used to start and fail partway. macOS jobs still run.
- The app no longer drops a reply with "Operation canceled" when the engine closes the connection right after sending it.
- `noodle doctor --json` includes the suggested fix for each issue, as the text output does.
- Containers reach the local model API at `host.docker.internal`. Requests could be refused or hang, most often right after the Linux VM started.
- A small imported GGUF no longer asks for far more memory than it needs. On a 16 GB Mac, a 0.6B model needed about 15 GB for its cache; it now runs on llama.cpp in about 2 GB. The first such model downloads llama.cpp (18 MB).

## [26.12.9]

### Added

- **Chat on Your Phone…** in Settings > Models shows a code that opens a chat page on your phone, answered by the model on this Mac over HTTPS. **Use Tailscale** makes it work away from home with no certificate to install.
- With network access on, other devices can also reach the model server over HTTPS, on the model port plus one (11346 by default). It uses its own certificate authority, limited to this Mac's name and private addresses, which you trust by hand on the other device.
- Muse Glimmer 1.5 30B in the model library, as an 8.9 GB 2-bit file that runs on a 16 GB Mac at about 8 tokens a second. Text only, and it thinks for a minute or two before each answer.
- `noodle model status` shows the last lines of a model server crash.
- **Open in Finder** mounts the Finder view first when it is not mounted.

### Changed

- Model engines updated: mlx-serve 26.12.6 and llama.cpp b13494.

### Fixed

- `mongo:8` starts under Testcontainers for Java: an `exec` or `attach` without an `Upgrade` header no longer announces chunked encoding.
- A file replaced or deleted on the Mac inside a shared folder is current for the next `docker run`, read-only folders included. It could be missing or stale for 1 to 2 seconds.
- Deleting shared folders no longer restarts the Linux VM. After about 17 deleted folders, the next few container starts crashed it and stopped every running container.
- A container no longer fails with `open bind source ... errno 2` when it is the first to use a folder after several hundred others were shared.
- Removing a container frees its log's disk space at once. An exec session open in another container could hold the space until it ended.
- `docker logs -f` no longer skips a whole file of output when a size-limited log rotates at the wrong moment.
- `noodle kubernetes shared-folders on` and `off` wait for the VM to restart instead of reporting that the engine cannot be reached.
- On macOS 27.3 a failed tool or runner download says so instead of reporting a checksum mismatch.
- Runner job folders with read-only Go modules are deleted instead of filling the disk.
- Opening a terminal tab no longer freezes the window while the app looks for docker.
- The sidebar starts right under the window buttons; the empty band and the line above its first row are gone.

## [26.12.8]

### Added

- `noodle agent` runs Claude Code in a sandbox on a copy of a folder, with egress limited in the guest, and you review the patch before `apply`.
- `noodle dev up` starts a repository's `devcontainer.json` with the official devcontainers CLI.
- Testcontainers suites for Java and Python run in the end-to-end tests; an empty `Cmd` or `Entrypoint` keeps the image's command.
- The app's Compose view shows a service graph with per-service logs.
- `noodle stacks`, `stacks isolate [--remap-ports]` and `stacks down [--volumes]`: one Compose stack per git worktree.
- macOS machines take snapshots, undo the last run, suspend and duplicate (app only).
- `noodle mcp` offers `machine_tree` and `machine_screenshot` inside machines; `noodle mcp --machines` adds click, type, key and scroll.
- `noodle runners macos-vm` runs macOS jobs in a throwaway VM (`noodle-runner-vm`, experimental).
- Containers and models share one memory budget (`noodle memory budget`).
- The Models page shows staged load progress, a reasoning block and mlx-serve's memory refusal reason.
- `noodle link --password` and `--password-stdin` put a login page in front of a public link.
- SOCKS5 proxy for pulls, pushes, builds and downloads, from the macOS setting or `ALL_PROXY`.
- `docker ps` filters `publish`, `expose`, `before`, `since` and `is-task`; `--mount` `volume-subpath`; `docker update` takes `-1` for unlimited.

### Changed

- Each image layer is stored once, on the VM disk.
- Repeat builds skip registry lookups for bases already on the Mac, and the builder stays up five minutes after a build.
- New volume disks use 72 MB instead of 1,149 MB.
- Compose and Testcontainers create requests with an empty `Cmd` keep the image's command.
- Testcontainers for Java starts: its privileged Ryuk reaper runs as an ordinary container, so it can reach the Docker socket.

### Fixed

- A failed `exec` names its errno.
- An idle mlx-serve whose memory stays resident after an unload is restarted once.
- Linux runner jobs no longer drop HTTPS requests during bursts of DNS lookups.
- The app's background sync no longer crashes when its environment goes away.

## [26.12.7]

### Fixed

- Linux machines start when a boot step stalls in `sysinit.target`.
- The footer's status items show a count with a text label.
- A mistyped `noodle` command prints one line naming the likely command instead of the whole help.
- `noodled` frees memory after `docker build`. Every base-image layer BuildKit read through the daemon stayed in memory, about 60 MB for `node:22-alpine`.
- Runners pick up a re-run's queued jobs. GitHub's queued-runs filter leaves out a re-run attempt, so the helper never saw its jobs and started no runner.
- The app's status bar reads free disk space with `statfs` too, so it no longer waits on the purgeable-space query on the main thread.
- Runners, model starts and uploads read free disk space with `statfs`. The macOS purgeable-space query they used could hang while disk images or simulators were busy, which left queued CI jobs with no runner.

## [26.12.6]

### Fixed

- The chat box's model name is a menu when two or more chat models are installed; the toolbar picker was hidden in narrow windows, including the default size.
- The assistant menu marks the current assistant and profile with a checkmark.
- Library speed for Qwen 4 uses its measured speed (about 25 words a second on an M4, not 65).
- Library rows that stream from disk say so; a model too big for the Mac shows one memory figure, and the reason wraps instead of being cut off.
- The Library's pin switch is now "Never unload", so it no longer reads like the keep-alive setting.
- Settings > Models explains keep-alive and requests at once under each control.
- Connections lines up the Cursor row with the others; the toolbar no longer draws an empty chip; chats in the sidebar line up with Create and Library.
- Tool cards keep their lines tight with a gap above the panel; the composer no longer repeats the model name under the picker.
- The menu bar names the running model the way the rest of the app does, and its Ask field always shows a placeholder.
- The assistant menu has a VoiceOver label.
- Chat images left by a cancelled turn are removed at the next launch.

## [26.12.5]

### Added

- Chat tools pass images they read (folder files, image links) to models that take images, with a thumbnail in the transcript.
- `noodle mcp` `read_file` returns images as MCP image content, up to 5 MB.

### Fixed

- `noodle mcp` tools time out (20 s web, 10 s search, 5 s reads) instead of hanging the agent.

## [26.12.4]

### Added

- Qwen 4 35B-A3B in the catalog at three sizes: 1-bit from 16 GB, 2-bit from 24 GB, 4-bit from 48 GB, served by llama.cpp with Qwen's sampling defaults. Qwen 4 gets a 32K context on 16 GB and 128K from 48 GB; other llama.cpp models get 32K from 24 GB.
- Gemma 4 12B and 26B-A4B in the catalog.
- Inkling 2 Mini 2-bit GGUF in the catalog for 16 GB Macs, served by llama.cpp.
- Model chat can read web pages and folders, write files after you approve, and undo the write. It also reads attached PDFs and text files and searches past chats.
- `noodle mcp`: an MCP server over stdio with read-only web page, folder list, file read and folder search tools, limited to folders added with `noodle mcp folders add`. `noodle mcp install --client claude-code|codex|cursor` adds it to the agent's config with a backup, and `--remove` takes it out.
- Model profiles: named sampling, thinking and system prompt settings for a model, from `noodle model profile`, picked in the chat's assistant menu.
- `noodle model pin` keeps a model loaded. On mlx-serve, an idle model unloads when swap grows by 512 MB since it loaded or pressure turns critical; a pinned one only at critical.
- `noodle model parallel N` sets how many requests a model serves at once (`-np` with a shared cache on llama.cpp, `--max-concurrent` on mlx-serve).
- Pin, rename and export chats to Markdown.
- The Library sorts models by fit for this Mac, shows expected speed, and says why a model is too big before the download.
- Menu bar panel with the local model, Start or Stop, memory used and an Ask field.
- Connect Continue from the Models page, with backup and undo.
- Disk space comes back to your Mac. After you remove images, containers or volumes, the Linux disk file (`~/.noodle/data.img`) shrinks by itself about 2 seconds later. `noodle disk reclaim` does it at once, and so does Clean Up in the app. Linux machines give deleted space back too, from their next start.
- `noodle disk autoprune 7`, or the switch in Settings > Resources, removes images that no container has used for 7 days. It is off until you turn it on, and it never touches volumes.

### Fixed

- Claude Code set up by Noodle failed with 401 when `ANTHROPIC_API_KEY` was set in the shell.
- `docker run` during an image cleanup waits for it instead of failing with "an image is being removed".
- `docker image inspect` and `docker history` report the same size whether or not a layer has been unpacked yet.
- `noodle disk reclaim` against an older guest counts it as nothing trimmed instead of failing.
- Retrying a chat message with audio reuses its transcript.
- Model errors say "model server" instead of "model runner".

## [26.12.3]

### Changed

- First run starts with a model picked for your Mac, then offers Containers and Runners.
- Docker setup leaves your default engine alone unless you choose otherwise, and asks which engine before it downloads the Docker tools.
- On new installs, ports published with `-p` listen on this Mac only. Turn on "Let other devices on my network reach published ports" in setup, or run `noodle setup --lan`, to open them to your network. Existing installs keep their current behaviour.
- New app icon: an amber noodle on a soft gray tile.
- Kubernetes shared folders start off for new clusters too. Turn them on with `noodle kubernetes shared-folders on`.
- Chat message actions (Copy, Regenerate, Delete) are also in a right-click menu and as VoiceOver actions.

### Fixed

- Containers that reach Docker through the socket inside the VM, such as CI jobs, can bind only folders you shared with Noodle, and can't mount runner caches or the SSH agent.
- macOS runner jobs get a fresh home folder, so they no longer see your git, SSH or GitHub settings.
- Local names answer only `.localhost` and `.noodle.local` hosts, and the not-found page no longer lists every name.
- First run asks you to move Noodle out of the disk image, checks free disk space before a model download, and explains network and disk errors plainly.
- `noodle doctor` flags an older `noodle` earlier on your PATH.
- VoiceOver names for unlabeled controls in Settings, chat and Create; the Kubernetes pods table and setup pages fit their space.

## [26.12.2]

### Changed

- New app icon: a flat navy tile with the container and noodle centred, matching the padding of the other apps in the family.

### Fixed

- The engine ran at background priority, which added about 6 ms to every `docker run` (19.8 ms against 14.1 ms). New installs run it at standard priority, and `noodle start` or `noodle doctor --fix` moves an existing install over.

## [26.12.1]

### Added

- First public beta release on GitHub (`v26.12.1`), signed DMG and Homebrew cask (`ansumanshah/tap/noodle`).
- Standalone `NoodleModels` and `NoodleRunners` library targets, plus `NoodleCLI`, `NoodleDaemon`, `NoodleMachine` and `NoodleGuest` layout.
- Site pages for moving from Docker Desktop, OrbStack, Ollama and LM Studio, and for Docker, local models and GitHub Actions runners on a Mac.
- Simplified Chinese README (`README.zh-CN.md`).

### Changed

- Removed the `Apps` screen from the Models sidebar so Models focuses on Chat, Create, Library and Connections.
- Unified memory and disk units in Settings (`GB`) and added a copy button to the Overview quickstart command.

### Fixed

- Library now shows a loading state on first open instead of flashing "No models yet" before the catalog finishes loading.
- Connections stopped state now directs users to start a model from Library.

## [26.11.9]

### Changed

- Published ports share one relay into the VM per port and keep guest connections ready.
- `docker build` uses the local base image unless `--pull`, exports only new layers and keeps BuildKit warm for 30 seconds.
- The guest keeps bind-mount page cache across opens when size and modification time match.
- Wake reuses the VM's network lease.
- A status bar under every page replaces the sidebar card. The menu bar shows Models, Containers and Runners.

### Fixed

- The first `docker build` no longer times out while BuildKit downloads.
- `noodle` exits with its error code instead of aborting when stderr is closed.
- Starting a model too big for free memory says so; Start picks an installed model that fits.
- Container logs with no output, Run Image naming, the Images In use column, the hidden sidebar's toggle, search across tabs and pages under the status bar.

## [26.11.8]

### Added

- `noodle doctor` prints a fix for every issue it cannot repair itself, and reports a Docker credential helper that is named in the Docker config but missing from PATH.
- `publish_address` in the settings file: a port published without an address (`-p 8080:80`) binds to that Mac address. Unset keeps Docker's default of every interface.
- `docker run --gpus driver=noodle-models` gives a container the local model endpoint. Plain `--gpus all` fails with Docker's own error and a hint, because containers get no GPU device on a Mac.
- `noodle memory reclaim` unloads an idle model and puts the idle VM to sleep. `noodle status --json` reports memory.

### Changed

- The website is shorter and lays out correctly on wide screens and phones.

## [26.11.7]

### Fixed

- Set Up for Claude Code and Codex works: MLX models now get a 32,768-token context. With the earlier 4,096 limit an agent's first request was refused as too long. GGUF models keep 4,096.

## [26.11.6]

### Added

- Set Up for Claude Code and Codex on the Connections page: one Noodle-owned settings file each, and the command that starts the agent on the local model.

### Changed

- The app icon drops the ground shadow and the three streaks.
- Container rows show the status as a dot and never clip the image name; a project shows only the start or stop button that applies until hovered.

## [26.11.5]

### Fixed

- Hovering a row on Overview shows a soft rounded highlight; the row's status no longer shows clipped behind its buttons.
- The first-container card closes on its own after 20 seconds and no longer says a container that has already exited is running.

### Changed

- The empty Containers page drops the glow and shows plain `docker run` when Docker already points at Noodle.

## [26.11.4]

### Fixed

- The window header no longer slides under the window buttons or the sidebar in a narrow window.

### Changed

- `noodle setup` prints aligned status rows in a terminal; piped output is unchanged.

## [26.11.3]

### Added

- App updates through a signed feed. Earlier versions need one manual upgrade.
- Bonsai 2 27B in the model catalog: Qwen 3.8 27B at 2 bits, the strongest chat model that loads on a 16 GB Mac.
- Inkling 2 Mini (2.5-bit for 24 GB Macs, 4-bit for 32 GB) and Inkling Small (128 GB) in the model catalog.

### Changed

- The model runtime is mlx-serve 26.11.4.

## [26.11.2]

### Added

- A welcome on first launch: pick Models, Containers or Runners, then download a starter model, connect the Docker tools and add a repo from one screen.

## [26.11.1]

First public release.

### Added

- Docker Engine API served from a Swift daemon over a Unix socket, with containers running in one Linux VM through Virtualization.framework and a static Zig guest agent as PID 1.
- Containers, images, volumes, IPv6 networks, Compose, Buildx and BuildKit builds through the standard `docker` CLI (`docker run --rm alpine echo hello`; setup selects the `noodle` context when no other engine is running, otherwise use `--context noodle`), plus amd64 images through Rosetta.
- Local HTTPS, single-node Kubernetes, Linux machines, pods, import from other Docker-compatible engines, and public links.
- Local names with no ports and local HTTPS: containers and Compose services answer at `NAME.localhost` and `NAME.noodle.local` on ports 80 and 443 without root, and `noodle names add NAME PORT` names a dev server already running on your Mac.
- Noodle Models: GGUF and MLX models through one pinned mlx-serve process, a chat page, an OpenAI-compatible endpoint with a required key, `noodle model run`, and `docker model` with Compose `models:`.
- Noodle Runners: GitHub Actions self-hosted runners on your Mac, single-use, in Linux containers or, opt-in for trusted repos, directly on macOS.
- A native SwiftUI window and menu bar app, and the `noodle` CLI (`setup`, `doctor`, `uninstall` and others).
- Apache-2.0 source for the engine, CLI, guest, Mac app and website.

### Known limits

- No independent security review of the privileged-container VM device policy.
- Tested on macOS 27.2. macOS 26, the stated minimum, has not been run.
- Builds are not reproducible.
- `docker model` and Compose `models:` end-to-end cases are pending.

[26.11.8]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.8
[26.11.7]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.7
[26.11.6]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.6
[26.11.5]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.5
[26.11.4]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.4
