<!--
SPDX-FileCopyrightText: 2026 Netbeheer Nederland

SPDX-License-Identifier: Apache-2.0
-->

# iec61850-websocket demo

Deployment and demo material for the **rti-demo** of
[iec61850-websocket](https://github.com/netbeheernederland/iec61850-websocket):
a system operator (**SO**, ACSI client) talking IEC 61850 over WebSocket to
flexibility service providers (**FSPs**, ACSI servers), watched and driven
from a web HMI.

This repository holds no application code. It pulls or builds the upstream
images and wires them together, with mTLS certificates, Keycloak, FSP
models and demo playbooks, for three deployment targets.

## Services

| Service          | Image       | Role                                              | Host port(s)  |
|------------------|-------------|---------------------------------------------------|---------------|
| `rti-hmi`        | `rti-hmi`   | Web HMI                                           | 80            |
| `rti-bff`        | `rti-bff`   | Backend-for-frontend; runs playbooks              | 3000          |
| `rti-so`         | `rti-so`    | System operator (ACSI client)                     | —             |
| `rti-fsp01`      | `rti-fsp`   | FSP on control point `cp1`, `model_1.py`          | 5001          |
| `rti-fsp02`      | `rti-fsp`   | FSP on control point `cp2`, `model_2.py`; connects to the SO at start | 5005 |
| `dr-leds-fsp02`, `dr-leds-so` | `dr-leds` | Plugin: two simulated LEDs for `rti-fsp02` and `rti-so` | — |
| `keycloak`       | Keycloak 26 | OAuth server, realm `iec61850-test`               | 8080, 8443    |
| `cert-generator` | Alpine      | One-off: mints the CA and TLS certificates        | —             |

Images are named `${RTI_IMAGE_REPO}/rti-<role>:${RTI_IMAGE_TAG}` (plugins
`.../dr-leds`, `.../dr-panel`), by default
`netbeheernederland/iec61850-websocket/rti-<role>:latest`. Published images
live under `ghcr.io/netbeheernederland/iec61850-websocket`, for amd64 and
arm64; they are public, so pulling needs no login. Upstream CI pushes them
on every push to `main` that changes an image (`latest`, and
`sha-<full commit>` to pin); `scripts/push-rti-demo.sh` pushes them by hand.
`rti-fsp01` connects to the display plugin `display_st7789` on
the network instead ([modules/fsp01/plugins.json](modules/fsp01/plugins.json)).

## Quick start (single host)

Requires Docker with Compose v2, and the images: either pull them from the
registry, or build them locally.

From the registry:

```bash
export RTI_IMAGE_REPO=ghcr.io/netbeheernederland/iec61850-websocket
docker compose up -d
```

Built locally, from the upstream `main` branch, for the host's own platform:

```bash
scripts/build-rti-demo.sh --platform linux/amd64     # on an arm64 host: linux/arm64/v8
docker compose up -d                                 # without RTI_IMAGE_REPO
```

`build-rti-demo.sh` builds `rti-fsp`, `rti-so`, `rti-bff`, `rti-hmi`,
`dr-leds` and `dr-panel` and loads them under the local names above, which
Compose uses when `RTI_IMAGE_REPO` is not set. Always pass `--platform`
here: without it the script builds both platforms, arm64 last, so the arm64
images are the ones left loaded, and an amd64 host runs those only under
emulation, if at all. Set `VITE_BFF_HOST` and `VITE_BFF_PORT` to build a BFF
address into the HMI. See [scripts/README.md](scripts/README.md) and
[docs/docker-images-github.md](docs/docker-images-github.md).

`cert-generator` runs first and fills the shared `certs` volume; every
other service mounts it read-only at `/certs`.

Each service's log level is set from the host environment, default `info`:
`BFF_LOG_LEVEL`, `HMI_LOG_LEVEL`, `SO_LOG_LEVEL` and `FSP_LOG_LEVEL` (both
FSPs), e.g. `FSP_LOG_LEVEL=debug docker compose up -d`. `HMI_BFF_HOST` and
`HMI_BFF_PORT` set the BFF address as the browser reaches it (default
`localhost:3000`).

Then:

- HMI: <http://localhost>
- BFF: <http://localhost:3000>
- Keycloak admin: <http://localhost:8080> (`admin` / `admin`)

The BFF reads its connections from
[modules/bff/config/connections.json](modules/bff/config/connections.json).
Check under HMI → Connections that the SO and both FSPs are registered.

### Without a clone: straight from GitHub

Compose can read this repository's `docker-compose.yml` from GitHub, so one
command starts the demo on any machine with Docker, without cloning:

```bash
RTI_IMAGE_REPO=ghcr.io/netbeheernederland/iec61850-websocket \
  docker compose -p rti-demo \
  -f https://github.com/netbeheernederland/iec61850-websocket-demo.git \
  up -d
```

Stop it with the same command and `down` instead of `up -d`.

**The HMI needs the BFF's host.** The browser talks to the BFF directly, at
`localhost:3000` by default, which only works with the browser on the Docker
host itself. From any other machine, set `HMI_BFF_HOST` to this machine's
fully qualified name. There is no project directory with an `.env` here, so
write an env file on the local machine first, with that name, and pass it
with `--env-file`:

```bash
echo "HMI_BFF_HOST=$(hostname -f)" > rti-demo.env
echo "RTI_IMAGE_REPO=ghcr.io/netbeheernederland/iec61850-websocket" >> rti-demo.env

docker compose -p rti-demo --env-file rti-demo.env \
  -f https://github.com/netbeheernederland/iec61850-websocket-demo.git \
  up -d
```

Check the file: `hostname -f` prints the short name only when the machine has
no domain set up (`/etc/hosts` or DNS); then write the full name, or an IP
address, by hand. Either way, use a name the users' browsers can resolve. `HMI_BFF_PORT` sets the port, default 3000.
Check what the HMI got with `docker exec rti-hmi env | grep BFF_`; after
changing the file, run `up -d` again and reload the page.

- Compose clones the repository into `~/.cache/docker-compose/<commit>/`,
  and the files the services mount (certificates config, Keycloak realm,
  models, plugin files, playbooks) come from that copy.
- `RTI_IMAGE_REPO` is needed: without it Docker looks for the images on
  Docker Hub. The published images hold amd64 and arm64, so each machine
  pulls its own.
- `-p rti-demo` keeps the project name the same for every commit, so `down`
  finds the running stack.
- Append `#<branch, tag or commit>` to the URL to pin a version, e.g.
  `...demo.git#483fc3e`; without it Compose takes `main`.
- The images are public: no `docker login` is needed.
- Connections and playbooks saved from the HMI land in the cached copy's
  `modules/bff/config/`; a newer commit starts from a fresh copy without them.
- `rti-fsp01` connects to the display plugin on its own network; elsewhere it
  lists that plugin as failed and retries, and the rest of the demo works.

## Running the demo

Playbooks script a demo as a list of steps (link, read, write, operate,
reports, …) that the BFF runs and checks. Run one from the HMI (Traffic →
Playbook) or from the command line with [uv](https://docs.astral.sh/uv/):

```bash
uv run playbooks/runner/run.py playbooks/demo.yaml
```

To record a playbook run as a video of the HMI:

```bash
uv run scripts/record_demo.py
```

See [playbooks/README.md](playbooks/README.md) and
[docs/recording-the-demo.md](docs/recording-the-demo.md).

## Deployment targets

| Target                 | Where                                                         | Guide                                                    |
|------------------------|---------------------------------------------------------------|----------------------------------------------------------|
| Single host            | `docker-compose.yml`                                          | this README                                              |
| VM fleet / Pis         | `setup/` (KVM + cloud-init), `scripts/` and `modules/{so,fsp}` (Pis) | [setup/README.md](setup/README.md)                |
| Kubernetes             | `deploy/` (Helm charts + ArgoCD ApplicationSets)              | [docs/kubernetes-argocd.md](docs/kubernetes-argocd.md)   |

For Raspberry Pis, `scripts/build-rti-demo.sh` (or `scripts/pull-rti-demo.sh`)
produces arm64 image archives (`build-rti-demo.sh` also amd64 ones, unless
given `--platform linux/arm64/v8`) and `scripts/deploy-rti-demo.sh` copies them,
with a role's compose file, to each Pi. `build-rti-demo.sh` builds the base
images `rti-fsp`, `rti-so`, `rti-bff` and `rti-hmi` and every upstream plugin
in `examples/rti-plugins/`: the IO plugin `dr-panel` and the sample plugin
`dr-leds`. `--plugins` picks the plugins a Pi runs, comma-separated or
`none`; by default so runs `dr-panel,dr-leds` and fsp `dr-leds`.
`pull-rti-demo.sh` pulls the arm64 `rti-fsp`, `rti-so`, `dr-panel` and
`dr-leds` instead, which is all the Pis run:

```bash
scripts/build-rti-demo.sh        # or: scripts/pull-rti-demo.sh
scripts/deploy-rti-demo.sh --start --role so 192.168.100.97 \
  --role fsp --cp cp1 --model modules/fsp01/models/model_1.py 192.168.100.98 \
  --plugins dr-panel,dr-leds --cp cp2 192.168.100.99
```

Or make a Pi image with the role in it and flash that, so the Pi starts it
on first boot without a deploy step:

```bash
setup/pi-user-data.sh --rpi 5 --hostname rti-fsp-pi5 \
  --role fsp --cp cp1 --model modules/fsp01/models/model_1.py
# -> setup/images/rti-fsp-pi5.img; setup/images/base-rti-raspios.img is unchanged
```

The base is Raspberry Pi OS Lite; with `--os ubuntu` it is Ubuntu Server 24.04.

See [setup/README.md](setup/README.md#writing-an-image-to-an-sd-card-or-ssd).

## Repository layout

```text
docker-compose.yml   single-host stack
modules/
  bff/config/        BFF connections.json
  fsp01/, fsp02/     FSP models (and plugins.json) for the compose stack
  fsp/, so/          per-role compose files for the Pis
  keycloak/          realm import (iec61850-test)
playbooks/           demo playbooks and the CLI runner
scripts/             image build/pull/deploy, demo recording, Keycloak checks
setup/               VM fleet: base images, cloud-init, certs config
deploy/              Helm charts, ArgoCD apps, per-installation values
docs/                guides, decisions (ADRs) and specs
```

## Documentation

- [Keycloak connection point authorization](docs/keycloak-setup.md)
- [Docker images on GitHub (GHCR)](docs/docker-images-github.md)
- [Kubernetes and ArgoCD](docs/kubernetes-argocd.md)
- [Recording the demo](docs/recording-the-demo.md)
- [Test certificates](setup/certs/README.md)
- [Architecture decision records](docs/decisions/README.md)
- Design specs and plans: [docs/specs/](docs/specs/)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to report issues, sign off your commits (DCO) and open a pull request.
This project follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

Licensed under the [Apache License 2.0](LICENSE). The license texts are in [LICENSES/](LICENSES/).
