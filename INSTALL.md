# Installation

1. [Requirements](#requirements)
2. [Simple installation](#simple-installation)
3. [Linux](#linux)
4. [Advanced installation](#advanced-installation)

## Requirements

### To use Claude (the basics)

| | Minimum | Recommended |
|---|---|---|
| System | Windows 10 64-bit version 22H2, or Windows 11 version 23H2 or later (Home or Pro) | Windows 11 |
| RAM | 8 GB | 16 GB |
| Free disk space | 15 GB | 30 GB |
| Processor | With virtualization (almost all since 2015) | — |
| Internet | Required | — |
| Account | Claude **Pro, Max or Team**, or an Anthropic API key | Not needed with a local model |

Claude's free plan doesn't include Claude Code. Without a paid account you can use a local model, with OpenCode or Open WebUI (see below).

Docker Desktop is free for personal and educational use, and for companies with fewer than 250 employees and less than 10 million dollars in annual revenue. Above that, it needs a paid licence.

**How to check your Windows version:** Windows key + R → type `winver` → Enter.

**How to check your RAM:** Settings → System → About → *Installed RAM*.

**How to check that virtualization is on:** Task Manager (Ctrl + Shift + Esc) → *Performance* → *CPU* → **Virtualization: Enabled**. If it says *Disabled*, it has to be turned on in the BIOS: the only step that may need technical help.

### To use a local model (optional)

| | Minimum | Recommended |
|---|---|---|
| Graphics card | NVIDIA with 6 GB of memory | NVIDIA with 12 GB or more |
| RAM | 16 GB | 32 GB |
| Extra free space | 10 GB | 30 GB |

Without an NVIDIA card, everything else works as normal.

## Simple installation

No commands. About 20 minutes in all.

The launcher's menus are in Spanish; each step below gives the key to press and what it does.

### Step 1. Install Docker Desktop

1. Go to https://www.docker.com/products/docker-desktop/ and click **Download for Windows**.
2. Open the downloaded file and click *OK* until it finishes.
3. **Restart the computer.**
4. Open **Docker Desktop** from the Start menu and accept the terms. You don't need an account: you can click *Skip*.
5. If it asks to install or update **WSL**, click the button that appears and restart if asked.
6. Wait until **Engine running** shows in green at the bottom left.

### Step 2. Install bulkhead

1. Go to https://github.com/abarriuso/bulkhead/releases/latest and download **bulkhead-setup.exe**.
2. Open it. If *"Windows protected your PC"* appears: **More info** → **Run anyway** (the installer isn't signed with a paid certificate).
3. Click **Next** until it finishes. It doesn't ask for administrator rights: it installs only for your user, with a **bulkhead** shortcut in the Start menu and, if you want, on the desktop.

To uninstall it: *Settings → Apps → Installed apps → bulkhead → Uninstall*. Your projects live in Docker and aren't deleted.

### Step 3. Start it

1. Open **bulkhead** from the Start menu or the desktop (the installer offers to open it at the end).
2. **Choose what you'll use** (*¿Qué vas a usar?*): type a number to tick or untick it, Enter to continue. With only *Claude Code* ticked, the projects can't connect to anything on your PC. **R** switches the internet access (*Salida a internet*): **strict** (the default) only reaches Anthropic, so your data can only go to Claude; **normal** also reaches GitHub, npm and PyPI, which you need to clone repositories or install dependencies.
3. A checklist (*Lo que necesitas*) shows everything your choice needs: Docker, WSL, the isolated environment and, for local AI, LM Studio or Ollama and a model. Red items have a numbered action next to them (install, open, download): press the number. The list checks itself every few seconds until everything is green; then press Enter. You can change your choice later with **R** on the main menu.

### Step 4. Create your first project

1. In the menu, type **N** (*Nuevo proyecto*, new project) and press Enter.
2. Type a short name, for example `test`.
3. Press Enter to start an empty project, or paste the address of a GitHub repository (it asks to use the normal network, only in that project).
4. Choose where its files live (*¿Dónde guardar los archivos?*):
   - **1, inside Docker** (recommended): nothing on your PC is within the agent's reach.
   - **2, a Windows folder, read-only**: the agent reads it at `/entrada` but can't change or delete anything in it; its own work stays inside Docker.
   - **3, a shared Windows folder**: the agent reads and writes it. The least isolated: don't run what the agent leaves there, and don't use Windows git or VS Code on it (git hooks and VS Code tasks would run on your PC unprotected).

   Before the agent sees a folder, bulkhead looks for keys and passwords in it and tells you what it finds. If you only want to hand over a few files, choose **1** and copy them in later with **F** (*Archivos*).

   Drive roots, your whole user folder, system folders, the bulkhead folder and another project's folder are refused.

Each project has its own container, with its files kept apart from the others.

### Step 5. Sign in to Claude

1. In the project menu, type **1** (Claude Code) and press Enter. It opens in a new tab.
2. A link appears: copy it, open it in the browser and sign in with your Claude account.
3. Copy the code the page shows and paste it into the black window (right-click to paste).

Each project has its own session: in each new project, Claude Code asks you to sign in the first time.

When you finish: **V** shows what changed and where it tried to connect, **9** goes back to an earlier backup and **F** saves your files as a ZIP in *Downloads*.

**No paid Claude account?** With an NVIDIA graphics card you can use a local model: see [Local model with LM Studio](#local-model-with-lm-studio).

### The next times

1. Open **Docker Desktop** and wait for *Engine running*.
2. Open **bulkhead** from the Start menu and choose the project by its number.

To learn how to work with the agents: [Working with agents](AGENTS-GUIDE.md).

## Linux

`iniciar.sh` is the Linux launcher: the same *¿Qué vas a usar?* screen, checklist, projects, shared folders and backups as on Windows, in the terminal.

1. Install [Docker Engine](https://docs.docker.com/engine/install/) with the Compose plugin, or [Docker Desktop for Linux](https://docs.docker.com/desktop/setup/install/linux/). Docker Desktop runs the containers inside a virtual machine; with Docker Engine they share your system's kernel, which isolates less.
2. Download the repository and start the launcher as your normal user, not with `sudo`:
   ```bash
   git clone https://github.com/abarriuso/bulkhead.git
   cd bulkhead
   ./iniciar.sh
   ```
3. Tick what you'll use and follow the checklist until everything is green. Steps that need `sudo` (adding you to the `docker` group, starting the service) show the full command and ask before running it. The `docker` group is equivalent to administrator rights: only give it to users you trust.

Differences from Windows:

- **Tools open in the same terminal.** When you close Claude Code or the terminal, you're back in the project menu.
- **Local model.** **llama.cpp inside Docker** is recommended (`./iniciar.sh --llamacpp`, needs the NVIDIA driver and [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)). Ollama and LM Studio only listen on `127.0.0.1` by default, which containers can't reach; the checklist explains how to open them, and doing so makes them visible on your network unless your firewall (ufw) blocks it.
- **Shared folders.** The same rules as on Windows: the root, your whole home folder, system folders (`/etc`, `/usr`, `/var`…), configuration folders (`~/.ssh`, `~/.config`…), the bulkhead folder and another project's folder are refused, and the real path (with links resolved) is the one checked and mounted. The agent runs as user 1000: if your user has another id, it may not be able to write to a read-write shared folder.
- `./iniciar.sh --comprobar` prints the checklist and exits with 0 when everything is ready; `./iniciar.sh --validar-carpeta PATH` tells you whether a folder can be shared.

## Advanced installation

### Without the installer

Download the repository (*Code → Download ZIP*), extract it and double-click `iniciar.cmd`. It works the same; the installer only adds the shortcuts and the uninstaller.

### Install with commands

In PowerShell as administrator:

```powershell
wsl --install
winget install -e --id Docker.DockerDesktop
winget install -e --id Git.Git
```

Restart, open Docker Desktop and wait for *Engine running*. Then, in a normal PowerShell:

```powershell
cd $HOME\Documents
git clone https://github.com/abarriuso/bulkhead.git
cd bulkhead
.\iniciar.cmd
```

With Git you can update it later with `git pull`.

### Optional settings

Edit the `.env` file in the folder (it is created on the first start) and run `iniciar.cmd` again:

| Variable | What for |
|---|---|
| `ANTHROPIC_API_KEY` | Use Claude Code with an API key (option 7) |
| `GIT_USER_NAME`, `GIT_USER_EMAIL` | Your git identity inside the container |

The other variables: [user manual](MANUAL.md#9-configuration).

### Local model with LM Studio

1. Update the NVIDIA driver: https://www.nvidia.com/Download/index.aspx
2. Install LM Studio 0.4.1 or later: https://lmstudio.ai (or `winget install -e --id ElementLabs.LMStudio`).
3. *Discover* → download a model ([recommended models](MANUAL.md#recommended-models)).
4. Load it with a context of **32768** and *GPU offload* at the maximum.
5. *Developer* → **Start Server**.
6. Double-click `iniciar.cmd`. For an agent in the project, option **3** (OpenCode local); for a chat in the browser, option **W** (Open WebUI) on the main screen.

### Local model with llama.cpp (without LM Studio)

1. Update the NVIDIA driver and restart Docker Desktop.
2. Check that Docker sees the graphics card:
   ```powershell
   docker run --rm --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi
   ```
3. Choose the model in `.env` (`LLAMACPP_HF_REPO`, see [recommended models](MANUAL.md#recommended-models)).
4. Start:
   ```powershell
   .\iniciar.cmd -LlamaCpp
   ```
5. The first start downloads the model. Follow the progress with `docker compose logs -f llamacpp`. In the project menu, option **3**.

### Installation problems

| Problem | Fix |
|---|---|
| Docker Desktop doesn't start or mentions virtualization | Turn on virtualization in the BIOS (*Intel VT-x* or *AMD-V / SVM*) |
| Docker Desktop asks for WSL | `wsl --update` in PowerShell as administrator, then restart |
| `access denied` when using Docker | `net localgroup docker-users "$env:USERNAME" /add` as administrator, then sign out |
| `failed to connect to the docker API` | Open Docker Desktop and wait for *Engine running* |

More problems: [user manual](MANUAL.md#12-troubleshooting).
