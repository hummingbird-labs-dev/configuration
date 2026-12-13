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
  caddy-v2.yml                 # External edge Caddy playbook (automatic HTTPS)
  container-registry.yml       # Docker Registry service playbook
  internal-edge.yml            # Internal edge Caddy playbook (LAN wildcard TLS)
  k8s.yml                      # Kubernetes control-plane and worker setup
  monitoring.yml               # Prometheus and Grafana service playbook
  sync-keys.yml                # Distribute managed-host SSH public keys
shared-tasks/
  apt-install-basic-tools.yml  # Reusable task file
  ssh-generate-key.yml         # Reusable task file
  ssh-ignore-host-check.yml    # Reusable task file
templates/
  docker-compose.registry.yml.j2  # Registry Compose file deployed by its playbook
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

Edit `.env` to provide the Caddy values used by `playbooks/caddy-v2.yml`
(`caddy_acme_email`, `caddy_root_host`, `caddy_ha_host`, `caddy_ha_upstream`, `caddy_k8s_upstream`,
`caddy_deploy_public_key`) and `playbooks/internal-edge.yml` (see below). `.env` is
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
ansible-playbook playbooks/caddy-v2.yml --check --diff
ansible-playbook playbooks/caddy-v2.yml
```

Always review the `--check --diff` result before an apply. Some tasks use
external installers or commands, so check mode cannot fully predict every
change.

## Run a service playbook

| Service                | Preview                                                            | Apply                                               |
| ---------------------- | ------------------------------------------------------------------ | --------------------------------------------------- |
| External edge (Caddy)  | `ansible-playbook playbooks/caddy-v2.yml --check --diff`           | `ansible-playbook playbooks/caddy-v2.yml`           |
| Container registry     | `ansible-playbook playbooks/container-registry.yml --check --diff` | `ansible-playbook playbooks/container-registry.yml` |
| Monitoring             | `ansible-playbook playbooks/monitoring.yml --check --diff`         | `ansible-playbook playbooks/monitoring.yml`         |
| Internal edge (Caddy)  | `ansible-playbook playbooks/internal-edge.yml --check --diff`      | `ansible-playbook playbooks/internal-edge.yml`      |
| Kubernetes cluster     | Review the playbook and inventory                                  | `ansible-playbook playbooks/k8s.yml`                |

Target a single host or inventory group during incremental rollout:

```sh
ansible-playbook playbooks/caddy-v2.yml --limit caddy_reverse_proxies
ansible-playbook playbooks/monitoring.yml --limit 10.10.1.103
```

The external edge playbook (`playbooks/caddy-v2.yml`) bootstraps the
`external-edge` LXC (`[caddy_reverse_proxies]` in `hosts.ini`). It installs Caddy
from its official repository, stores runtime values in `/etc/caddy/caddy.env`,
and creates a restricted `edge-deploy` user (it may only reload Caddy) used by
GitHub Actions. **The Caddyfile lives in the [`edge`](../edge) repo (`external/Caddyfile`)** and is
deployed by its pipeline; this playbook only seeds a placeholder and never
overwrites it. Set these in the local, Git-ignored `.env` (placeholders in
`.env.example`); the playbook asserts they are set:

```yaml
caddy_acme_email: "you@example.com"             # ACME account email
caddy_root_host: "<root-hostname>"             # apex site served from k8s
caddy_ha_host: "<ha-hostname>"               # Home Assistant public hostname
caddy_ha_upstream: "http://<ha-host>:8123"      # Home Assistant upstream
caddy_k8s_upstream: "http://<ingress-ip>:80"    # ingress-nginx LoadBalancer
caddy_deploy_public_key: "ssh-ed25519 AAAA..."  # public half of the deploy key
```

Preview and apply:

```sh
ansible-playbook playbooks/caddy-v2.yml --check --diff
ansible-playbook playbooks/caddy-v2.yml
ansible-playbook playbooks/caddy-v2.yml --tags config   # or: install, service, cleanup
```

To publish or unpublish a hostname, edit `external/Caddyfile` in the `edge` repo and
merge to `main` (see its README); no playbook run is needed. Ports `80` and
`443` must be reachable from the internet for automatic certificates. The
playbook also idempotently removes any legacy `caddy-pull-agent` units.

The internal edge playbook (`playbooks/internal-edge.yml`) builds Caddy with the
Cloudflare DNS module on the `internal-edge` LXC (`[internal_edge]` in
`hosts.ini`). It terminates TLS for the LAN with one wildcard certificate
(`*.<internal_edge_domain>`, Cloudflare DNS-01) and reverse-proxies each entry of
`internal_edge_services` at `<name>.<internal_edge_domain>`; unknown hostnames
are dropped. Set `cloudflare_api_token`, `internal_edge_acme_email`,
`internal_edge_domain` and `internal_edge_services` in the Git-ignored `.env`
(placeholders in `.env.example`). Add or remove a service by editing that list and
re-running the playbook. Point LAN DNS (for example UniFi local DNS) for
`*.<internal_edge_domain>` at the `internal-edge` host.

The monitoring playbook installs Prometheus from the distribution repository
and Grafana from its signed official repository, then enables both services.
Run a focused phase when needed:

```sh
ansible-playbook playbooks/monitoring.yml --tags install
ansible-playbook playbooks/monitoring.yml --tags service
```

The container registry listens without authentication on private-LAN port
`5000`. This playbook does not configure a host or network firewall; do not
expose that port to the public internet. Because the registry uses HTTP, merge
the following setting into each trusted Docker client's
`/etc/docker/daemon.json`, then restart Docker:

```json
{
  "insecure-registries": ["<registry-host>:5000"]
}
```

After applying the registry playbook, a configured client on the trusted LAN
can use it as follows:

```sh
sudo systemctl restart docker
docker pull alpine:latest
docker tag alpine:latest <registry-host>:5000/alpine:latest
docker push <registry-host>:5000/alpine:latest
```

The registry playbook supports focused installation, configuration, and
deployment runs:

```sh
ansible-playbook playbooks/container-registry.yml --tags install
ansible-playbook playbooks/container-registry.yml --tags config
ansible-playbook playbooks/container-registry.yml --tags deploy
```

`playbooks/k8s.yml` configures a single control-plane node and workers with
Kubernetes v1.28, installs Calico, and joins only workers that have not yet
been configured. It does not reboot nodes. Run focused phases when creating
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
