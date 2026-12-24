# Hummingbird Labs Configuration

Ansible configuration for the Hummingbird Labs homelab. Provision the
infrastructure first from [`../infrastructure`](https://github.com/hummingbird-labs-dev/infrastructure),
then use this directory to configure the created hosts.

## Layout

```text
ansible.cfg                    # Ansible defaults and inventory location
.env.example                   # Local secret-variable template
hosts.ini.example              # Inventory template without host addresses
requirements.yml               # Required Ansible collections
playbooks/
  external-edge.yml                 # External edge Caddy playbook (automatic HTTPS)
  internal-edge.yml            # Internal edge Caddy bootstrap (LAN wildcard TLS)
  infisical.yml                # Infisical LXC (Docker Compose: Infisical, Postgres, Redis)
  registry.yml                 # Registry LXC (Docker Compose: registry:2, htpasswd auth)
  devbox.yml                   # Devbox LXC (Claude Code, gh, Node.js, kubectl); role in playbooks/roles/devbox
  proxmox-backups.yml          # Scheduled Proxmox vzdump job for the infisical and registry LXCs
  k8s.yml                      # Kubernetes control-plane and worker setup
  node-exporter.yml            # node_exporter on edge LXCs (scraped by in-cluster Prometheus)
  sync-keys.yml                # Distribute managed-host SSH public keys
shared-tasks/
  apt-install-basic-tools.yml  # Reusable task file
  caddy-install.yml            # Caddy repository and package (both edge playbooks)
  caddy-config-setup.yml       # Config account, Caddyfile pull sync, seeded files (both edge playbooks)
  caddy-legacy-cleanup.yml     # Removes the old SSH deploy account (both edge playbooks)
  infisical-agent.yml          # Infisical agent that renders caddy.env (both edge playbooks)
  caddy-handlers.yml           # Restart Caddy handler (both edge playbooks)
  ssh-generate-key.yml         # Reusable task file
  ssh-ignore-host-check.yml    # Reusable task file
  docker-install.yml           # Docker Engine and Compose (infisical and registry playbooks)
  docker-handlers.yml          # Restart Docker handler
vars/
  caddy.yml                    # Variables shared by both edge playbooks
  docker.yml                   # Docker apt repository settings
  services.yml                 # Image versions and paths; hostnames derive from lan_domain
templates/                     # Compose files, Infisical env file and dump script
```

The files in `playbooks/` are runnable entry points. The task files in
`shared-tasks/` are imported by those playbooks and should not be run
directly.

## First-time setup

Run every command below from `configuration/` so Ansible loads `ansible.cfg`
and `hosts.ini`:

```sh
cd configuration
ansible-galaxy collection install -r requirements.yml
cp .env.example .env
cp hosts.ini.example hosts.ini
chmod 600 .env
```

Edit `.env` (see `.env.example`; Caddy runtime values come from Infisical via each host's
Infisical agent, and the Caddyfile is pulled from the [`edge`](../edge) repo). `.env` is
YAML despite its name and is ignored by Git. Use an encrypted Ansible Vault
file instead of plaintext `.env` when collaborating or automating applies.

Replace the placeholders in the local `hosts.ini` with the private IP
addresses or hostnames created by Terraform, then verify reachability.
`hosts.ini` is ignored by Git so inventory addresses are not committed:

```sh
ansible-inventory --graph
ansible all -m ping
```

`ansible.cfg` uses `hosts.ini`, connects as `root` by default, and disables
host-key verification. `playbooks/k8s.yml` instead connects as `ubuntu`.
Ensure the corresponding private keys are available to the control host and
each target permits the required sudo access.

## Provision and configure a host

The usual workflow is:

```sh
# From infrastructure/
terraform -chdir=environments/homelab init
terraform -chdir=environments/homelab plan
terraform -chdir=environments/homelab apply

# From configuration/
ansible all -m ping
ansible-playbook playbooks/external-edge.yml --check --diff
ansible-playbook playbooks/external-edge.yml
```

Always review the `--check --diff` result before an apply. Some tasks use
external installers or commands, so check mode cannot fully predict every
change.

## Run a service playbook

| Service                | Preview                                                            | Apply                                               |
| ---------------------- | ------------------------------------------------------------------ | --------------------------------------------------- |
| External edge (Caddy)  | `ansible-playbook playbooks/external-edge.yml --check --diff`           | `ansible-playbook playbooks/external-edge.yml`           |
| Node exporter (edge)   | `ansible-playbook playbooks/node-exporter.yml --check --diff`      | `ansible-playbook playbooks/node-exporter.yml`      |
| Internal edge (Caddy)  | `ansible-playbook playbooks/internal-edge.yml --check --diff`      | `ansible-playbook playbooks/internal-edge.yml`      |
| Infisical (LXC)        | `ansible-playbook playbooks/infisical.yml --check --diff`          | `ansible-playbook playbooks/infisical.yml`          |
| Registry (LXC)         | `ansible-playbook playbooks/registry.yml --check --diff`           | `ansible-playbook playbooks/registry.yml`           |
| Proxmox backups        | `ansible-playbook playbooks/proxmox-backups.yml --check --diff`    | `ansible-playbook playbooks/proxmox-backups.yml`    |
| Kubernetes cluster     | Review the playbook and inventory                                  | `ansible-playbook playbooks/k8s.yml`                |

Target a single host or inventory group during incremental rollout:

```sh
ansible-playbook playbooks/external-edge.yml --limit caddy_reverse_proxies
ansible-playbook playbooks/node-exporter.yml --limit internal_edge
```

The external edge playbook (`playbooks/external-edge.yml`) bootstraps the
`external-edge` LXC (`[caddy_reverse_proxies]` in `hosts.ini`). It installs Caddy
from its official repository, seeds a placeholder `/etc/caddy/caddy.env`,
and creates a `caddy-config` account (no login, no SSH key; it may only own Caddy's two config
files and reload/restart Caddy). **No push access is needed:** a systemd timer
(`caddyfile-sync`, every 2 minutes) downloads `external/Caddyfile` from the public
[`edge`](../edge) repo, runs `caddy validate` against the host's own `caddy.env`, and reloads Caddy
only if the file changed and is valid (a bad file never replaces the running one). `caddy.env` is
rendered from Infisical (`/edge/external`) by the Infisical agent (below); this playbook only seeds
placeholders and never overwrites them.

Focus a phase with `--tags install`, `deploy`, `config` or `service`.

To publish or unpublish a hostname, edit `external/Caddyfile` in the `edge` repo and
merge to `main` (see its README); no playbook run is needed. Ports `80` and
`443` must be reachable from the internet for automatic certificates.

The internal edge playbook (`playbooks/internal-edge.yml`) builds Caddy with the
Cloudflare DNS module on the `internal-edge` LXC (`[internal_edge]` in
`hosts.ini`) and, like the external edge, only bootstraps it: the `caddy-config` account, the
`caddyfile-sync` timer (pulling `internal/Caddyfile`), a placeholder `caddy.env` and an empty
Caddyfile. `caddy.env` (`CLOUDFLARE_API_TOKEN`, `CADDY_ACME_EMAIL`, `LAN_DOMAIN`, `INFISICAL_UPSTREAM`,
`REGISTRY_UPSTREAM`, `INTERNAL_HOSTS`, `CLUSTER_UPSTREAM`) comes from Infisical `/edge/internal`.
Point LAN DNS (for example UniFi local DNS) for
the internal hostnames at the `internal-edge` host.

## Infisical and registry LXCs

Infisical and the container registry run outside the cluster, each in its own LXC
(`infisical` and `registry`, defined in `infrastructure/environments/homelab/locals.tf`),
so neither depends on Kubernetes being healthy to start, and Proxmox backs both up. They
run under Docker Compose; the services are reached only through the internal edge Caddy at
`infisical.<lan_domain>` and `registry.<lan_domain>` (TLS ends there; the LXCs listen on
plain HTTP on their LAN address, ports `8080` and `5000`).

Their secrets cannot live in Infisical (Infisical must start first), so they come from the
local `.env`: `lan_domain` (the one place the LAN domain is defined for these hosts),
`infisical_encryption_key`, `infisical_auth_secret`, `infisical_postgres_password`,
`infisical_redis_password` and `registry_users`. Use an Ansible Vault file instead of
plaintext `.env` for anything beyond a single operator. **Keep an offline copy of
`infisical_encryption_key`:** without it a database backup cannot be decrypted.

- **Registry auth:** `registry_users` are written as bcrypt htpasswd entries; every push
  and pull needs credentials. Give each consumer (CI, cluster, humans) its own user.
- **Backups:** `playbooks/proxmox-backups.yml` schedules a nightly snapshot vzdump of both
  LXCs (02:30, zstd, keep 7 daily / 4 weekly / 3 monthly) to `proxmox_backup_storage`. The
  Infisical LXC also writes a logical `pg_dump` at 01:30 (`/var/backups/infisical`, kept 7
  days) so a restore does not depend on a crash-consistent Postgres snapshot. Backups on
  the same Proxmox storage as the guests do not survive losing the host: point
  `proxmox_backup_storage` at separate storage and copy it off-site.
- **Registry garbage collection** is manual (deletes are enabled). From `/opt/registry` on
  the registry LXC: `docker compose stop registry`, then
  `docker compose run --rm --no-deps registry garbage-collect /etc/docker/registry/config.yml`,
  then `docker compose start registry`.

The migration from the in-cluster instances is in
[`infrastructure/docs/lxc-services.md`](../infrastructure/docs/lxc-services.md).

### Infisical agent on the edge hosts

Both edge playbooks also install the Infisical CLI and run `infisical agent` as a service (user
`caddy-config`). The agent logs in with a Universal Auth machine identity (client ID and secret in
`.env`, one identity per edge with read access to `/edge/internal` or `/edge/external`), renders
`/etc/caddy/caddy.env` from that folder every minute and restarts Caddy when it changes. It connects
straight to the Infisical LXC, never through the edge Caddy, so Caddy and Infisical do not depend on
each other. If Infisical is down the last rendered file stays and Caddy keeps running. The Caddyfile
itself is pulled from the public `edge` repo (`caddyfile-sync`), so the hosts need no deploy key and
the repo's workflow only validates pull requests.

Prometheus and Grafana run in the Kubernetes cluster (see the
[`platform`](https://github.com/hummingbird-labs-dev/platform) repo). The
node-exporter playbook (`playbooks/node-exporter.yml`) installs the
distribution `prometheus-node-exporter` package on the edge LXCs
(`[caddy_reverse_proxies]`, `[internal_edge]`, `[infisical]` and `[registry]`) and enables it on port `9100`.
The in-cluster Prometheus scrapes those hosts; the target list
(`NODE_EXPORTER_TARGETS`, comma-separated `host:9100`) lives in Infisical
`/platform-services/monitoring`, not in git. Cluster nodes are covered by the chart's
node-exporter DaemonSet. Install node-exporter on the Proxmox host manually
(`apt install prometheus-node-exporter`) and add it to `NODE_EXPORTER_TARGETS`.

`playbooks/k8s.yml` configures a single control-plane node and workers with
Kubernetes v1.28, installs Calico, and joins only workers that have not yet
been configured, so new workers (for example VMs on a second Proxmox host) are added by listing them under `[k8s_worker_nodes]` and re-running the playbook. It does not reboot nodes. Run focused phases when creating
or rebuilding the cluster:

```sh
ansible-playbook playbooks/k8s.yml --tags install
ansible-playbook playbooks/k8s.yml --tags cluster
ansible-playbook playbooks/k8s.yml --tags join
```

## Distribute SSH keys

After the service playbooks have generated host keys, distribute every managed
host's public key to every inventory host:

```sh
ansible-playbook playbooks/sync-keys.yml --tags ssh
```

This grants every managed host root access to every other managed host. Review
the inventory and intended trust boundary before running it.

## Secrets and state

Never commit `.env`, Terraform variable files, Terraform state, private keys,
API tokens, or passwords. Terraform state is local to
`infrastructure/environments/homelab/`; see the infrastructure README for
backend and state-management guidance.
