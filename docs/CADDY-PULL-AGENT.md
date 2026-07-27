# Caddy Pull Agent Deployment Guide

## Overview

The Caddy Pull Agent is a polling-based system that automatically pulls the
latest `Caddyfile` from the GitHub repository and reloads Caddy when changes
are detected. This eliminates the need for SSH-based deployments.

## Components

- **Script:** `scripts/caddy-pull-agent.sh` — Polls GitHub for changes and deploys
- **Systemd Service:** `systemd/caddy-pull-agent.service` — Manages the agent process
- **Systemd Timer:** `systemd/caddy-pull-agent.timer` — Runs the agent every 5 minutes
- **Ansible Task:** `shared-tasks/caddy-pull-agent-deploy.yml` — Automates deployment

## Deployment

### Automated Deployment (Recommended)

The polling agent is automatically deployed when running the Caddy Ansible
playbook:

```bash
ansible-playbook playbooks/caddy.yml -i hosts.ini
```

This will:
1. Copy the polling script to `/usr/local/bin/caddy-pull-agent.sh`
2. Deploy the systemd service and timer files
3. Enable and start the polling agent timer

### Manual Deployment

If you need to deploy manually:

```bash
# Copy the script
sudo cp scripts/caddy-pull-agent.sh /usr/local/bin/
sudo chmod +x /usr/local/bin/caddy-pull-agent.sh

# Copy systemd files
sudo cp systemd/caddy-pull-agent.service /etc/systemd/system/
sudo cp systemd/caddy-pull-agent.timer /etc/systemd/system/

# Enable and start
sudo systemctl daemon-reload
sudo systemctl enable caddy-pull-agent.timer
sudo systemctl start caddy-pull-agent.timer
```

## Configuration

### GitHub Repository

The polling agent is configured to pull from:
- **Repository:** `hummingbird-labs-dev/edge`
- **Branch:** `main`
- **File:** `Caddyfile`

To modify these, edit the variables in `scripts/caddy-pull-agent.sh`:

```bash
GITHUB_REPO="hummingbird-labs-dev/edge"
GITHUB_BRANCH="main"
```

### Polling Interval

The default polling interval is **5 minutes**. To change it, edit
`systemd/caddy-pull-agent.timer`:

```ini
[Timer]
OnBootSec=1min
OnUnitActiveSec=5min  # Change this value
```

Accepted formats: `30s`, `1min`, `5min`, `1h`, etc.

## Monitoring and Logs

### View Status

```bash
# Check timer status
sudo systemctl status caddy-pull-agent.timer

# Check service status
sudo systemctl status caddy-pull-agent.service
```

### View Logs

```bash
# Live logs
sudo journalctl -u caddy-pull-agent.service -f

# Last 50 lines
sudo journalctl -u caddy-pull-agent.service -n 50

# Logs from the last hour
sudo journalctl -u caddy-pull-agent.service --since "1 hour ago"
```

### Application Logs

The polling agent also logs to `/var/log/caddy-pull-agent.log` (if it exists).
Check this file for detailed debugging:

```bash
sudo tail -f /var/log/caddy-pull-agent.log
```

## Testing

### Manual Trigger

To test the polling agent without waiting for the timer:

```bash
sudo /usr/local/bin/caddy-pull-agent.sh
```

The exit code indicates success or failure:
- `0` — Success (either no changes or changes deployed successfully)
- `1` — Error (check logs for details)

### Debug Mode

Enable debug logging by running:

```bash
sudo DEBUG=1 /usr/local/bin/caddy-pull-agent.sh
```

### Dry Run (Check What Would Change)

The polling agent does not have a built-in dry-run mode, but you can simulate one:

```bash
# Download the Caddyfile
curl -s https://raw.githubusercontent.com/hummingbird-labs-dev/edge/main/Caddyfile -o /tmp/Caddyfile.check

# Compare with current
diff /tmp/Caddyfile.check /etc/caddy/Caddyfile

# Validate the file
sudo caddy validate --config /tmp/Caddyfile.check --envfile /etc/caddy/caddy.env
```

## Troubleshooting

### Agent Not Running

1. Check if the timer is active:
   ```bash
   sudo systemctl list-timers
   ```

2. Check systemd logs:
   ```bash
   sudo journalctl -u caddy-pull-agent.timer
   ```

3. Manually run the script to see any errors:
   ```bash
   sudo /usr/local/bin/caddy-pull-agent.sh
   ```

### Caddyfile Validation Fails

If the polling agent detects changes but validation fails:

1. Check the agent logs:
   ```bash
   sudo journalctl -u caddy-pull-agent.service -n 100
   ```

2. Manually validate the Caddyfile:
   ```bash
   sudo caddy validate --config /etc/caddy/Caddyfile --envfile /etc/caddy/caddy.env
   ```

3. Check the environment file exists:
   ```bash
   sudo cat /etc/caddy/caddy.env
   ```

### Network Issues

If GitHub is unreachable, the polling agent will skip that run and retry in 5 minutes.
This is expected behavior.

## Reverting Changes

If the polling agent deploys a bad Caddyfile:

1. The previous version is backed up to `/etc/caddy/Caddyfile.backup`
2. Restore it manually:
   ```bash
   sudo cp /etc/caddy/Caddyfile.backup /etc/caddy/Caddyfile
   sudo systemctl reload caddy
   ```

3. Check the Git history in the edge repository to identify the issue
4. Push a corrected Caddyfile to the main branch

## Security Considerations

- The polling agent runs as `root` to modify `/etc/caddy/Caddyfile` and reload Caddy
- GitHub raw URLs are public, so this only works with public repositories
- The script uses `curl` with `-f` (fail on HTTP errors) for safety
- Caddyfile changes are validated before deployment

## Performance

- **Startup delay:** ~1 minute after boot (OnBootSec)
- **Polling interval:** 5 minutes
- **Execution time:** Typically 1-5 seconds (faster if no changes detected)
- **Network requirement:** HTTPS access to GitHub (raw.githubusercontent.com)

## Next Steps

- Review the [edge repository README](../../edge/README.md) for how to make changes
- Test the polling agent manually: `sudo /usr/local/bin/caddy-pull-agent.sh`
- Monitor logs after the first automated run
