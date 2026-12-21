import type { Product } from './site';

// Search landing pages ("X alternative", "do Y on a Mac"). Every number comes from the benchmarks page
// (content/docs/(reference)/benchmarks.mdx, public/data/*.json); every command from the docs.
// Each page says when the other tool is the better pick. Competitor numbers stay on /benchmarks.

export interface ComparePage {
  slug: string;
  product: Product['id'];
  /** <title>, written as the search people type. */
  title: string;
  description: string;
  eyebrow: string;
  h1: string;
  lede: string;
  points: { title: string; text: string }[];
  steps: { text: string; code?: string }[];
  /** Honest section: when the other tool is the better pick, or limits to know. */
  stay: { title: string; items: string[] };
  faq: { q: string; a: string }[];
}

const install = { text: 'Install Noodle. Apple silicon, macOS 26 or later.', code: 'brew install --cask ansumanshah/tap/noodle' };

export const comparePages: ComparePage[] = [
  {
    slug: 'docker-desktop-alternative',
    product: 'containers',
    title: 'Docker Desktop alternative for Mac',
    description: 'Noodle runs your docker, Compose and Buildx commands in one small Linux VM that sleeps when idle. docker run in 14.7 ms. Free and open source.',
    eyebrow: 'Docker Desktop alternative',
    h1: 'Keep your docker commands. Drop Docker Desktop.',
    lede: 'Same docker, Compose and Buildx commands. Noodle runs them in one small Linux VM that goes to sleep when you stop typing.',
    points: [
      { title: 'docker run in 14.7 ms', text: 'Docker Desktop took 124 ms on the same M4 Mac mini, with the same CPU and memory limits.' },
      { title: 'Ten containers in 232 MB', text: 'Docker Desktop needed 1,473 MB for the same ten. Median of three passes.' },
      { title: 'Zero wakeups when idle', text: 'Leave it running all day. With the VM asleep the daemon holds about 7 MB and never wakes the CPU.' },
      { title: 'No licence to buy', text: 'Apache-2.0. Use it at a company of any size. Docker Desktop needs a paid plan past a certain company size.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context next to Docker Desktop’s. Your current setup keeps working.', code: 'noodle setup --no-use' },
      { text: 'Copy your images across. Docker Desktop keeps its copy.', code: 'noodle import desktop-linux --images' },
      { text: 'Try it on one project. docker context use desktop-linux takes you back.', code: 'docker context use noodle' },
    ],
    stay: {
      title: 'When to keep Docker Desktop',
      items: [
        'You need Windows or Linux hosts. Noodle runs on Apple silicon Macs with macOS 26 or later.',
        'Your team uses Docker Desktop extensions, or IT manages Docker sign-in for you.',
        'I have tested import against isolated engines, not yet a real Docker Desktop install. Keep both until your images and volumes check out.',
      ],
    },
    faq: [
      { q: 'Does docker compose work?', a: 'Yes. Noodle speaks the Docker Engine API, so the docker CLI, Compose and Buildx work unchanged.' },
      { q: 'Do amd64 images run?', a: 'Yes, through Rosetta. An amd64 docker run took 18.4 ms.' },
      { q: 'Can I go back?', a: 'Yes. docker context use desktop-linux returns to Docker Desktop. Both stay installed.' },
    ],
  },
  {
    slug: 'orbstack-alternative',
    product: 'containers',
    title: 'Open-source OrbStack alternative',
    description: 'Docker containers, Linux machines and Kubernetes on your Mac, open source under Apache-2.0 and free at work. Engine cold start in 338 ms.',
    eyebrow: 'OrbStack alternative',
    h1: 'An OrbStack alternative you can read and build.',
    lede: 'Docker containers, Ubuntu and Alpine machines and a small Kubernetes cluster on your Mac. The app, the daemon and NoodleGuest are all on GitHub under Apache-2.0.',
    points: [
      { title: 'Up in 338 ms from cold', text: 'That is from nothing running to the first Docker reply. OrbStack took 2.5 s on the same Mac.' },
      { title: 'docker run in 14.7 ms', text: 'OrbStack took 169.5 ms in the same run, same CPU and memory limits.' },
      { title: 'Free at work too', text: 'No commercial licence. If something breaks, you can read the code that broke.' },
      { title: 'Plus local models and CI', text: 'The same app runs AI models and takes GitHub Actions jobs. Ignore those tabs if you only want containers.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context next to OrbStack’s.', code: 'noodle setup --no-use' },
      { text: 'Copy your images across. OrbStack keeps its copy.', code: 'noodle import orbstack --images' },
      { text: 'Switch one project over and see how it feels.', code: 'docker context use noodle' },
      { text: 'Need a Linux machine too?', code: 'noodle machine create dev --distro ubuntu' },
    ],
    stay: {
      title: 'When OrbStack is the better pick',
      items: [
        'OrbStack reads files from mounted folders faster, and creates small files faster. If your dev loop lives in a bind mount, measure both.',
        'OrbStack has run on far more Macs than Noodle has. You will hit edges it has already sanded off.',
        'I have tested import against isolated engines, not yet a real OrbStack install. Keep both until your data checks out.',
      ],
    },
    faq: [
      { q: 'Can I keep OrbStack installed?', a: 'Yes. Pick an engine per command with --context, or switch with docker context use.' },
      { q: 'Is there Kubernetes?', a: 'A single-node k3s cluster on the same engine: noodle kubernetes start.' },
      { q: 'Do .localhost names work?', a: 'Yes. Web containers answer at name.localhost without sudo or a hosts-file edit.' },
    ],
  },
  {
    slug: 'docker-on-mac',
    product: 'containers',
    title: 'Docker on Mac without Docker Desktop',
    description: 'Run docker, Compose and Buildx on an Apple silicon Mac without Docker Desktop. Noodle sets up the Docker CLI and runs containers in a small Linux VM.',
    eyebrow: 'Docker on a Mac',
    h1: 'Docker on your Mac, without Docker Desktop.',
    lede: 'Noodle sets up the real Docker CLI if you have none and runs one test container. Compose and Buildx download the first time you call them.',
    points: [
      { title: 'The real docker CLI', text: 'Setup reuses what you have. If you have nothing, it downloads the upstream CLI (19.6 MB) and checks it against a pinned checksum.' },
      { title: 'Wakes in 137 ms', text: 'The VM sleeps once you stop. Your next docker command wakes it before you notice.' },
      { title: 'amd64 images work', text: 'They run through Rosetta, so the x86-only image your team ships still starts.' },
    ],
    steps: [
      install,
      { text: 'Open Noodle, choose Containers and follow setup. Or from a terminal:', code: 'noodle setup' },
      { text: 'Run your first container.', code: 'docker run --rm alpine echo hello' },
      { text: 'Start your project.', code: 'docker compose up' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'Noodle needs an Apple silicon Mac with macOS 26 or later.',
        'An image built only for another architecture will not start.',
      ],
    },
    faq: [
      { q: 'Do I need sudo?', a: 'No. Setup adds a Docker context and a LaunchAgent for your user.' },
      { q: 'How do I remove it?', a: 'noodle uninstall removes what Noodle set up and keeps your data. Add --delete-data --yes to delete that too.' },
    ],
  },
  {
    slug: 'kiri-alternative',
    product: 'containers',
    title: 'Kiri alternative for Mac',
    description: 'Noodle runs Docker containers on Apple silicon with docker run in 14.7 ms, 152 parallel starts a second and zero idle wakeups. Apache-2.0, free at work.',
    eyebrow: 'Kiri alternative',
    h1: 'Two fast Docker engines. Pick by what you run.',
    lede: 'Kiri and Noodle both speak the Docker Engine API, both are Apache-2.0, and both are quick. They ran the same 64-row suite on one M4 Mac mini. Here is where they split.',
    points: [
      { title: 'docker run in 14.7 ms', text: 'On the default bridge network. Kiri took 51.8 ms in the same run.' },
      { title: '152 containers a second', text: 'Parallel starts through the docker CLI. Kiri managed 27 a second.' },
      { title: 'The VM goes to sleep', text: 'Noodle had 0 idle wakeups a second against Kiri’s 15.9, and wakes in 137 ms on your next command.' },
      { title: 'Up in 338 ms from cold', text: 'Nothing running to the first Docker reply. Kiri took 615 ms.' },
      { title: 'Builds and amd64', text: 'An uncached docker build took 196 ms against 509 ms. An amd64 docker run took 18.4 ms against 59.9 ms.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context next to Kiri’s.', code: 'noodle setup --no-use' },
      { text: 'Find Kiri’s context name, then copy its images across.', code: 'docker context ls' },
      { text: 'Copy the images. Kiri keeps its copy.', code: 'noodle import <kiri-context> --images' },
      { text: 'Switch one project over.', code: 'docker context use noodle' },
    ],
    stay: {
      title: 'When Kiri is the better pick',
      items: [
        'Kiri was faster with --network none (13.0 ms against 14.0 ms) and on exec, by 6 to 29 percent on rows under 15 ms.',
        'Kiri pushed 38 Gbit/s through one iperf stream. Noodle pushed 3.1. If containers move a lot of data between each other, that gap matters.',
        'Kiri runs on Intel Macs, macOS 14, Windows through WSL 2 and Linux. Noodle needs Apple silicon and macOS 26.',
        'Kiri created and deleted small files on volumes about 1.6× faster.',
      ],
    },
    faq: [
      { q: 'Can I run both?', a: 'Yes. Each has its own Docker context. Pick per command with --context, or switch with docker context use.' },
      { q: 'Does Noodle have Linux machines and Kubernetes too?', a: 'Yes. noodle machine create dev --distro ubuntu, and a single-node k3s cluster with noodle kubernetes start.' },
      { q: 'What else is in the app?', a: 'Local AI models and GitHub Actions runners. They stay off until you open them.' },
    ],
  },
  {
    slug: 'podman-alternative',
    product: 'containers',
    title: 'Podman alternative for Mac',
    description: 'Run your docker and Compose commands on an Apple silicon Mac. Noodle started in 338 ms from cold where Podman took 9.4 s, and held ten containers in 232 MB.',
    eyebrow: 'Podman alternative',
    h1: 'Docker commands on a Mac, without a Podman machine.',
    lede: 'Podman on a Mac runs inside a podman machine VM. Noodle runs one small VM too, tuned for the Docker CLI you already type, and it sleeps when you stop.',
    points: [
      { title: 'Up in 338 ms', text: 'From nothing running to the first Docker reply. Podman took 9.4 s on the same Mac.' },
      { title: 'docker run in 14.7 ms', text: 'Podman took 86.0 ms through the same docker CLI, with the same CPU and memory limits.' },
      { title: 'Ten containers in 232 MB', text: 'Host memory with ten idle containers. Podman needed 1,223 MB. Median of three passes.' },
      { title: 'Quiet when idle', text: 'Zero wakeups a second while idle. Podman woke the CPU 50 times a second.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context. Podman keeps working.', code: 'noodle setup --no-use' },
      { text: 'Start the Podman machine, then copy its images.', code: 'noodle import podman --images' },
      { text: 'Point docker at Noodle.', code: 'docker context use noodle' },
    ],
    stay: {
      title: 'When Podman is the better pick',
      items: [
        'You want rootless containers with no daemon, or pods as a first-class idea. Noodle copies images, not pods.',
        'You need Windows or Linux hosts. Noodle runs on Apple silicon Macs with macOS 26.',
        'Your team standardised on podman commands and Podman Desktop’s Kind or Minikube clusters.',
      ],
    },
    faq: [
      { q: 'Do volumes come across?', a: 'Yes, with noodle import podman --volumes. Stop the containers that write to them first, then check the data before deleting anything.' },
      { q: 'Does docker compose work?', a: 'Yes. Noodle speaks the Docker Engine API, so Compose and Buildx work unchanged.' },
    ],
  },
  {
    slug: 'colima-alternative',
    product: 'containers',
    title: 'Colima alternative with a Mac app',
    description: 'Noodle runs docker, Compose and Buildx on Apple silicon with a Mac app and a CLI. docker run in 14.7 ms against 123.9 ms, cold start in 338 ms against 10.8 s.',
    eyebrow: 'Colima alternative',
    h1: 'Colima’s quiet setup, with an app and a faster start.',
    lede: 'Colima gives you Docker on a Lima VM from the terminal. Noodle does the same job with one small VM, a Mac app, and a VM that goes to sleep.',
    points: [
      { title: 'Up in 338 ms', text: 'From nothing running to the first Docker reply. Colima took 10.8 s on the same Mac.' },
      { title: 'docker run in 14.7 ms', text: 'Colima took 123.9 ms in the same run, same CPU and memory limits.' },
      { title: 'Disk space comes back', text: 'Delete images and Noodle returns the space to macOS. Colima’s VM disk returned none in the same test.' },
      { title: 'File watchers work', text: 'Save a file on the Mac and the container sees the event in about 13 ms. Colima forwards no events by default.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context next to Colima’s.', code: 'noodle setup --no-use' },
      { text: 'Copy your images across. Colima keeps its copy.', code: 'noodle import colima --images' },
      { text: 'Switch one project over.', code: 'docker context use noodle' },
    ],
    stay: {
      title: 'When Colima is the better pick',
      items: [
        'You are on an Intel Mac, an older macOS or Linux. Colima runs on all of them. Noodle needs Apple silicon and macOS 26.',
        'You want containerd or Incus instead of Docker. Noodle runs the Docker engine only.',
        'You want an MIT-licensed CLI and nothing with a window. Noodle’s CLI works alone, but the app is part of the package.',
      ],
    },
    faq: [
      { q: 'Is there Kubernetes?', a: 'Yes, a single-node k3s cluster: noodle kubernetes start.' },
      { q: 'Do amd64 images run?', a: 'Yes, through Rosetta. An amd64 docker run took 18.4 ms. Colima took 129.4 ms.' },
    ],
  },
  {
    slug: 'apple-container-alternative',
    product: 'containers',
    title: 'Apple container alternative with Docker Compose',
    description: 'Apple’s container CLI runs one VM per container. Noodle runs your docker, Compose and Buildx commands in one shared VM on macOS 26. Apache-2.0.',
    eyebrow: 'Apple container alternative',
    h1: 'Apple’s container is great. Your Compose file needs Docker.',
    lede: 'Apple’s container runs each container in its own lightweight VM, with its own CLI. Noodle keeps the docker CLI, Compose and Buildx you already use, on one shared VM.',
    points: [
      { title: 'The Docker Engine API', text: 'docker, docker compose and docker buildx talk to Noodle with no changes, through a normal Docker context.' },
      { title: 'One VM for all containers', text: 'Containers share one Linux VM, so ten idle containers held 232 MB of host memory in total.' },
      { title: 'docker run in 14.7 ms', text: 'Warm, through the docker CLI, on an M4 Mac mini.' },
      { title: 'Machines, Kubernetes, models', text: 'Ubuntu and Alpine machines, a k3s cluster, local AI models and GitHub Actions runners in the same app.' },
    ],
    steps: [
      install,
      { text: 'Set up the docker CLI and a noodle context.', code: 'noodle setup' },
      { text: 'Run the Compose file you already have.', code: 'docker compose up' },
    ],
    stay: {
      title: 'When Apple’s container is the better pick',
      items: [
        'You want each container in its own VM, for stronger isolation between them. Noodle shares one VM.',
        'You want a tool from Apple, written in Swift, with its own container CLI and nothing else in the box.',
        'I have not benchmarked Apple’s container, so there are no speed claims against it here.',
      ],
    },
    faq: [
      { q: 'Do they need the same Mac?', a: 'Both need Apple silicon and macOS 26 or later.' },
      { q: 'Can I keep Apple’s container installed?', a: 'Yes. They do not share state, and the docker CLI only talks to Noodle through its own context.' },
    ],
  },
  {
    slug: 'rancher-desktop-alternative',
    product: 'containers',
    title: 'Rancher Desktop alternative for Mac',
    description: 'Noodle runs docker, Compose, Buildx and a k3s cluster on Apple silicon in one small VM that sleeps when idle. A native Mac app, Apache-2.0.',
    eyebrow: 'Rancher Desktop alternative',
    h1: 'Docker and k3s on your Mac, in a native app.',
    lede: 'Rancher Desktop puts Docker or containerd and Kubernetes in an Electron app on three platforms. Noodle does Docker and k3s on Apple silicon only, in a SwiftUI app.',
    points: [
      { title: 'docker run in 14.7 ms', text: 'Warm, through the docker CLI, on an M4 Mac mini.' },
      { title: 'About 7 MB when idle', text: 'With the VM asleep the daemon holds 6.5 to 7.1 MB and never wakes the CPU.' },
      { title: 'k3s when you ask', text: 'noodle kubernetes start runs a single-node cluster on the same engine. Off by default.' },
      { title: 'Plus local models and CI', text: 'The same app runs AI models and GitHub Actions runners. Ignore those tabs if you only want containers.' },
    ],
    steps: [
      install,
      { text: 'Add a noodle context. Rancher Desktop keeps working.', code: 'noodle setup --no-use' },
      { text: 'On the dockerd engine, copy your images across.', code: 'noodle import rancher-desktop --images' },
      { text: 'Start the cluster if you need one.', code: 'noodle kubernetes start' },
    ],
    stay: {
      title: 'When Rancher Desktop is the better pick',
      items: [
        'You need to pick a Kubernetes version, or test across several. Noodle runs one pinned k3s.',
        'You use containerd and nerdctl. Noodle runs the Docker engine only.',
        'Your team spans Windows, Linux and Intel Macs. Noodle is for Apple silicon with macOS 26.',
        'I have not benchmarked Rancher Desktop, so there are no speed claims against it here.',
      ],
    },
    faq: [
      { q: 'Does kubectl work?', a: 'Yes. noodle kubernetes use-context adds a noodle entry to ~/.kube/config, after backing the file up.' },
      { q: 'Can I keep Rancher Desktop installed?', a: 'Yes. Pick an engine per command with --context.' },
    ],
  },
  {
    slug: 'ollama-alternative',
    product: 'models',
    title: 'Ollama alternative for Mac with chat and an API',
    description: 'Run GGUF and MLX models on your Mac in an app with chat, an OpenAI and Anthropic compatible API, and one-click Claude Code and Codex setup.',
    eyebrow: 'Ollama alternative',
    h1: 'Local models with a chat window and an API.',
    lede: 'Pick a model and press Run. It answers in a chat window and on a local URL your scripts can call.',
    points: [
      { title: 'First words in 312 ms', text: 'Long prompt, Qwen3 0.6B, the same GGUF file on both. Ollama took 328 ms.' },
      { title: 'GGUF and MLX', text: 'Pull from the catalog, or give it a Hugging Face repo.' },
      { title: 'Speaks OpenAI and Anthropic', text: 'Chat Completions, Responses, Anthropic Messages, embeddings and speech, all on one local URL with a key.' },
      { title: 'Claude Code on a local model', text: 'Models > Connections > Set Up writes one file of its own. It never touches your existing agent settings.' },
    ],
    steps: [
      install,
      { text: 'Run a model.', code: 'noodle model run qwen3.5-4b' },
      { text: 'Print the URL, model ID and key for your own apps.', code: 'noodle model endpoint' },
    ],
    stay: {
      title: 'When Ollama is the better pick',
      items: [
        'Ollama generated text about 1.3× faster in my run, and used about half the memory.',
        'Noodle does not serve Ollama’s own API (/api/chat, /api/tags). A tool that only speaks Ollama needs the OpenAI URL instead.',
        'Ollama runs on Windows and Linux, and has its own chat app. Noodle is for Apple silicon Macs with macOS 26.',
      ],
    },
    faq: [
      { q: 'Does it work offline?', a: 'Yes, after the model downloads. Chats run with Wi-Fi off.' },
      { q: 'Can other devices use my models?', a: 'Only if you turn it on with noodle model network on. Every request needs your key.' },
    ],
  },
  {
    slug: 'lm-studio-alternative',
    product: 'models',
    title: 'Open-source LM Studio alternative for Mac',
    description: 'An open-source Mac app for local AI models: chat, an OpenAI and Anthropic compatible API, and one-click Claude Code and Codex setup. Apache-2.0, no account.',
    eyebrow: 'LM Studio alternative',
    h1: 'Local models, in an app you can read.',
    lede: 'Chat with GGUF and MLX models and serve them to your own scripts and agents. No account, and the source is on GitHub under Apache-2.0.',
    points: [
      { title: 'Source on GitHub', text: 'The app, the server and the CLI. Build it yourself if you would rather not trust a download.' },
      { title: 'Control-Option-Space', text: 'Asks a question over whatever app you are in. Shortcuts and Spotlight work too.' },
      { title: 'Your agent, your model', text: 'One click points Claude Code or Codex at the model you have running.' },
      { title: 'Containers if you want them', text: 'Docker containers and GitHub Actions runners live in the same app. They stay off until you open them.' },
    ],
    steps: [
      install,
      { text: 'Open Noodle, pick a model and press Run. Or from a terminal:', code: 'noodle model run qwen3.5-4b' },
      { text: 'Bring a model from Hugging Face.', code: 'noodle model pull hf.co/<org>/<repo>' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'I have not benchmarked LM Studio, so there are no speed claims against it here.',
        'LM Studio runs MLX models too, and on Windows and Linux. Noodle is for Apple silicon Macs with macOS 26.',
      ],
    },
    faq: [
      { q: 'Does it need an account?', a: 'No. There is no sign-in and no telemetry.' },
      { q: 'Can I keep models on an external drive?', a: 'Yes: noodle model location /Volumes/Fast/models.' },
    ],
  },
  {
    slug: 'jan-alternative',
    product: 'models',
    title: 'Jan alternative for Mac with MLX models',
    description: 'A Mac app for local AI that runs MLX and GGUF models, chats with pictures, audio and video, and serves an OpenAI and Anthropic compatible API. Apache-2.0.',
    eyebrow: 'Jan alternative',
    h1: 'A local chat app built only for the Mac.',
    lede: 'Jan is a good open-source chat app on every desktop. Noodle does one platform: Apple silicon, with MLX models next to GGUF and a chat window one shortcut away.',
    points: [
      { title: 'MLX and GGUF', text: 'Both formats run through one runtime. Pull from the catalog or name a Hugging Face repo.' },
      { title: 'Pictures, audio and video in chat', text: 'Drop up to four images, a video and an audio clip into a message, when the model can read them.' },
      { title: 'Control-Option-Space', text: 'A question box opens over whatever app you are in. Ask Noodle also works from Shortcuts and Spotlight.' },
      { title: 'A Create tab', text: 'Pictures, speech and short video clips from a prompt, made on your Mac.' },
      { title: 'OpenAI and Anthropic on one URL', text: 'Chat Completions, Responses and Anthropic Messages, plus embeddings and speech, behind one local key.' },
    ],
    steps: [
      install,
      { text: 'Open Noodle, pick a model and press Run. Or from a terminal:', code: 'noodle model run qwen3.5-4b' },
      { text: 'Bring a model you already use from Hugging Face.', code: 'noodle model pull hf.co/<org>/<repo>' },
      { text: 'Keep big models on an external drive.', code: 'noodle model location /Volumes/Fast/models' },
    ],
    stay: {
      title: 'When Jan is the better pick',
      items: [
        'You use Windows or Linux, or share one setup across them. Noodle is for Apple silicon Macs with macOS 26.',
        'You want OpenAI, Anthropic or Mistral models in the same chat as local ones. Noodle runs local models only.',
        'You rely on MCP tools or custom assistants inside the chat. Noodle’s chat has neither.',
        'I have not benchmarked Jan, so there are no speed claims against it here.',
      ],
    },
    faq: [
      { q: 'Does it need an account?', a: 'No. There is no sign-in and no telemetry.' },
      { q: 'Can my other apps use the model?', a: 'Yes. noodle model endpoint prints a local URL, model ID and key for any OpenAI or Anthropic client.' },
      { q: 'What else is in the app?', a: 'Docker containers and GitHub Actions runners. They stay off until you open them, and the app idles at about 7 MB.' },
    ],
  },
  {
    slug: 'omlx-alternative',
    product: 'models',
    title: 'oMLX alternative: MLX models with chat and an API',
    description: 'Run MLX and GGUF models on an Apple silicon Mac with a chat window, a Create tab and an OpenAI and Anthropic compatible API. Containers and CI runners in the same app.',
    eyebrow: 'oMLX alternative',
    h1: 'MLX models, a chat window and the rest of your dev tools.',
    lede: 'oMLX is a fast MLX server with a menu bar app. Noodle serves MLX too, and wraps it in a chat app with Docker containers and GitHub Actions runners next door.',
    points: [
      { title: 'Chat that takes media', text: 'Images, a video clip and an audio clip in one message, plus Control-Option-Space to ask from any app.' },
      { title: 'GGUF in the same runtime', text: 'MLX and GGUF models run through one mlx-serve process. No second engine to set up.' },
      { title: 'Claude Code and Codex in one click', text: 'Models > Connections > Set Up points either agent at the model you have running. Your own agent settings stay untouched.' },
      { title: 'One app, about 7 MB idle', text: 'Containers and runners live beside your models and stay off until you open them.' },
    ],
    steps: [
      install,
      { text: 'Run an MLX model from the catalog.', code: 'noodle model run qwen3-0.6b-mlx' },
      { text: 'Or bring the MLX repo you already serve from Hugging Face.', code: 'noodle model pull hf.co/<org>/<repo>' },
      { text: 'Print the URL, model ID and key for your scripts.', code: 'noodle model endpoint' },
    ],
    stay: {
      title: 'When oMLX is the better pick',
      items: [
        'You serve many requests at once. oMLX does continuous batching and keeps KV cache on SSD between turns, built for long agent sessions.',
        'You want several models loaded with per-model pinning and timeouts, or a reranker endpoint. Noodle does not have those.',
        'You are on macOS 15. oMLX supports it. Noodle needs macOS 26.',
        'I have not benchmarked oMLX, so there are no speed claims against it here.',
      ],
    },
    faq: [
      { q: 'Does it speak the Anthropic API?', a: 'Yes. Chat models answer /v1/messages next to the OpenAI endpoints, with the same key.' },
      { q: 'Can I keep models on an external drive?', a: 'Yes: noodle model location /Volumes/Fast/models.' },
      { q: 'Does it work offline?', a: 'Yes, after the model downloads. Chats run with Wi-Fi off.' },
    ],
  },
  {
    slug: 'local-llm-mac',
    product: 'models',
    title: 'Run a local LLM on your Mac',
    description: 'Run AI models on an Apple silicon Mac, offline after the download. Chat in an app or call an OpenAI compatible API on localhost.',
    eyebrow: 'Local AI on a Mac',
    h1: 'Run an AI model on your Mac, offline.',
    lede: 'Download a model once. After that you can turn Wi-Fi off and keep chatting. Nothing you type leaves the Mac.',
    points: [
      { title: 'Paste the private stuff', text: 'Contracts, customer data, code you have not shipped. Prompts and replies stay on this machine.' },
      { title: 'Starts at 0.35 GB', text: 'The default chat model is 3.06 GB. Try a small one first if disk is tight.' },
      { title: 'Memory comes back', text: 'A model unloads after 30 seconds, 5 minutes or 1 hour idle. You pick.' },
    ],
    steps: [
      install,
      { text: 'Open Noodle. It starts on Models. Pick one and press Run. Or:', code: 'noodle model run qwen3.5-4b' },
      { text: 'Call it from code with any OpenAI client.', code: 'noodle model endpoint' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'Needs an Apple silicon Mac with macOS 26 or later.',
        'Bigger models need more memory. If replies crawl, try a smaller one.',
      ],
    },
    faq: [
      { q: 'Which model should I start with?', a: 'The default chat model in the catalog, 3.06 GB. Smaller ones start at 0.35 GB.' },
      { q: 'Can I generate images or speech?', a: 'Yes. Images, speech and short videos are generated on your Mac.' },
    ],
  },
  {
    slug: 'github-actions-runner-mac',
    product: 'runners',
    title: 'Self-hosted GitHub Actions runner on Mac',
    description: 'Run GitHub Actions jobs on your own Mac with one line in your workflow. A fresh runner per job, Linux containers and native macOS with your Xcode.',
    eyebrow: 'GitHub Actions on your Mac',
    h1: 'Run your GitHub Actions jobs on your Mac.',
    lede: 'Change one line in a workflow and the job runs on your Mac, in a runner that is thrown away afterwards.',
    points: [
      { title: 'One line in your workflow', text: 'runs-on: [self-hosted, noodle]. That is the whole change.' },
      { title: 'A clean runner every job', text: 'GitHub’s own runner, pinned by version and checksum. Nothing leaks from one job into the next.' },
      { title: 'Your Xcode, natively', text: 'macOS jobs run on your Apple silicon, so Metal and on-device model tests work.' },
      { title: 'No minutes bill', text: 'Hosted macOS runners cost $0.062 a minute. The Mac on your desk is already paid for.' },
    ],
    steps: [
      install,
      { text: 'Connect a repo.', code: 'noodle runners add owner/repo' },
      { text: 'Point a Linux job at your Mac.', code: 'runs-on: [self-hosted, noodle]' },
      { text: 'Or a macOS job, pinned to an Xcode.', code: 'runs-on: [self-hosted, noodle-macos, xcode-26]' },
    ],
    stay: {
      title: 'Good to know',
      items: [
        'Public repos are off by default. A fork’s pull request could run code on your Mac, so they need --allow-public.',
        'macOS jobs run as you, in a fresh folder, without a sandbox. Use them for repos you trust.',
        'Jobs only run while your Mac is awake and Noodle is open. Close the lid and they wait.',
      ],
    },
    faq: [
      { q: 'How long does a runner stay warm?', a: 'One runner per repo waits 5 minutes after a job, so the next push skips registration.' },
      { q: 'Where do Linux jobs run?', a: 'In a fresh container per job on Noodle’s engine. Toolchains and caches stay per repo.' },
    ],
  },
  {
    slug: 'self-hosted-runner-mac',
    product: 'runners',
    title: 'Self-hosted macOS runner: cut your GitHub Actions bill',
    description: 'Hosted macOS runners cost $0.062 a minute on GitHub. Run the same jobs on a Mac you own with GitHub’s official runner, one fresh runner per job.',
    eyebrow: 'macOS runner cost',
    h1: 'Your macOS CI minutes, on a Mac you already own.',
    lede: 'GitHub bills hosted macOS runners at $0.062 a minute. At 10,000 minutes a month that is $620, and a base Mac mini costs $899. Noodle turns the Mac into a runner with one line in your workflow.',
    points: [
      { title: 'Pays for a Mac mini in 44 days', text: 'At 10,000 macOS minutes a month on GitHub’s hosted rate. Electricity and free allowances left out.' },
      { title: 'GitHub’s own runner', text: 'Pinned by version and SHA-256, registered just in time for one job and removed afterwards.' },
      { title: 'A fresh folder per job', text: 'macOS jobs get an APFS clone of the runner install, deleted when the job ends.' },
      { title: 'Nothing runs while off', text: 'No process, no timer, no network. While on, it asks GitHub about your repos every 10 seconds.' },
    ],
    steps: [
      install,
      { text: 'Connect a repo and allow macOS jobs.', code: 'noodle runners add owner/repo --macos' },
      { text: 'Point the job at your Mac, pinned to the Xcode major you have.', code: 'runs-on: [self-hosted, noodle-macos, xcode-26]' },
      { text: 'Linux jobs can run on the same Mac in containers.', code: 'runs-on: [self-hosted, noodle]' },
    ],
    stay: {
      title: 'When hosted runners are the better pick',
      items: [
        'You need many macOS jobs at once. Noodle runs one macOS job and two Linux jobs at a time per Mac.',
        'You need a clean, throwaway machine per job. macOS jobs run as you, in a fresh folder, without a sandbox.',
        'The repo is public. A fork’s pull request could run code on your Mac, so Noodle refuses public repos unless you pass --allow-public.',
        'Your Mac sleeps or travels. Jobs run only while it is awake and Noodle is open.',
      ],
    },
    faq: [
      { q: 'Does my Mac stay awake for a job?', a: 'Yes. Noodle holds a sleep assertion while a runner is alive and releases it when the last one ends.' },
      { q: 'How fast does a job start?', a: 'A repo’s first job starts within about 10 seconds. After a job, a warm runner waits 5 minutes, so the next push starts in about 3 seconds.' },
      { q: 'Does it work for organisations?', a: 'Not yet. Runners register per repo. Organisation-level runners and Windows jobs are left out.' },
    ],
  },
];

export const comparePage = (slug: string) => comparePages.find((p) => p.slug === slug);
