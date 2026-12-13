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
  caddy.yml                    # Caddy reverse proxy service playbook (Cloudflare DNS-01)
  caddy-v2.yml                 # Standard Caddy reverse proxy playbook (automatic HTTPS)
  container-registry.yml       # Docker Registry service playbook
  github-runner.yml            # GitHub Actions runner service playbook
  k8s.yml                      # Kubernetes control-plane and worker setup
  monitoring.yml               # Prometheus and Grafana service playbook
  sync-keys.yml                # Distribute managed-host SSH public keys
shared-tasks/
  apt-install-basic-tools.yml  # Reusable task file
  ssh-generate-key.yml         # Reusable task file
  ssh-ignore-host-check.yml    # Reusable task file
templates/
  Caddyfile.j2                 # Caddyfile deployed by playbooks/caddy.yml
  caddyfile-v2.j2              # Caddyfile deployed by playbooks/caddy-v2.yml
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

Edit `.env` to provide the Cloudflare API token (only needed by
`playbooks/caddy.yml`), the GitHub personal access
token, and the Caddy values used by `playbooks/caddy-v2.yml`
(`caddy_acme_email`, `caddy_ha_domain`, `caddy_ha_upstream`). The runner playbook requires a classic personal access token with
`admin:org`; private-repository runners also need `repo` access. `.env` is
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
ansible-playbook playbooks/caddy.yml --check --diff
ansible-playbook playbooks/caddy.yml
```

Always review the `--check --diff` result before an apply. Some tasks use
external installers or commands, so check mode cannot fully predict every
change.

## Run a service playbook

| Service                | Preview                                                            | Apply                                               |
| ---------------------- | ------------------------------------------------------------------ | --------------------------------------------------- |
| Caddy (standard HTTPS) | `ansible-playbook playbooks/caddy-v2.yml --check --diff`           | `ansible-playbook playbooks/caddy-v2.yml`           |
| Caddy (Cloudflare DNS) | `ansible-playbook playbooks/caddy.yml --check --diff`              | `ansible-playbook playbooks/caddy.yml`              |
| Container registry     | `ansible-playbook playbooks/container-registry.yml --check --diff` | `ansible-playbook playbooks/container-registry.yml` |
| Monitoring             | `ansible-playbook playbooks/monitoring.yml --check --diff`         | `ansible-playbook playbooks/monitoring.yml`         |
| GitHub Actions runners | `ansible-playbook playbooks/github-runner.yml --check --diff`      | `ansible-playbook playbooks/github-runner.yml`      |
| Kubernetes cluster     | Review the playbook and inventory                                  | `ansible-playbook playbooks/k8s.yml`                |

Target a single host or inventory group during incremental rollout:

```sh
ansible-playbook playbooks/caddy.yml --limit caddy_reverse_proxies
ansible-playbook playbooks/monitoring.yml --limit 10.10.1.103
```

The standard Caddy playbook (`playbooks/caddy-v2.yml`) needs no Cloudflare
token or custom Caddy build. Set these values in the local, Git-ignored
`.env` (placeholders live in `.env.example`); the playbook asserts they are set
and not placeholders before making changes:

```yaml
caddy_acme_email: "you@example.com"        # ACME account email
caddy_ha_domain: "ha.example.com"          # public hostname Caddy serves
caddy_ha_upstream: "http://<ha-host>:8123" # Home Assistant upstream
```

Optionally set these in `.env` to change the Kubernetes ingress proxy (defaults
shown). `caddy_k8s_domains` is a list, so add more hostnames to route them all
to the cluster; each needs a DNS record pointing at the edge host. Caddy
preserves the `Host` header so ingress-nginx routes by hostname:

```yaml
caddy_k8s_domains: ["apps.hummingbirdlabs.dev"]
caddy_k8s_upstream: "http://10.10.1.120:80"   # ingress-nginx LoadBalancer
```

Then preview and apply (limit to the edge host if desired):

```sh
ansible-playbook playbooks/caddy-v2.yml --check --diff
ansible-playbook playbooks/caddy-v2.yml
ansible-playbook playbooks/caddy-v2.yml --tags install   # or: config, service, cleanup
```

It installs Caddy from its official package repository, renders
`templates/caddyfile-v2.j2` (a site block reverse-proxying `caddy_ha_domain`
to `caddy_ha_upstream`, plus one for `caddy_k8s_domains` to `caddy_k8s_upstream`), validates it, and enables the service. Caddy obtains
certificates automatically via HTTP-01/TLS-ALPN-01, so ports `80` and `443`
must be reachable from the internet and `caddy_ha_domain` must resolve to the
edge host. It also idempotently removes any legacy `caddy-pull-agent` units
and script.

The Cloudflare DNS-01 Caddy playbook (`playbooks/caddy.yml`) supports focused runs:

```sh
ansible-playbook playbooks/caddy.yml --tags install
ansible-playbook playbooks/caddy.yml --tags config
```

It installs Caddy from its official package repository, adds the Cloudflare
DNS module when absent, stores the token in `/etc/caddy/caddy.env` with
restrictive permissions, renders `templates/Caddyfile.j2` for the standalone
Home Assistant reverse proxy (`ha.hummingbirdlabs.dev`), and validates it
before restarting Caddy. It also idempotently removes any legacy
`caddy-pull-agent` units and script if present.

The GitHub runner playbook preserves persistent, root-owned runners in
`/root/actions-runner`. It only requests GitHub's one-hour registration token
when the runner is not yet configured, then enables the runner service. Run a
specific phase when needed:

```sh
ansible-playbook playbooks/github-runner.yml --tags install
ansible-playbook playbooks/github-runner.yml --tags configure
ansible-playbook playbooks/github-runner.yml --tags service
```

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
