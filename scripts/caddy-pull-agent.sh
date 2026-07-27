#!/bin/bash
# Caddy Pull Agent - Polls GitHub repo for Caddyfile changes and reloads Caddy
# This script is designed to run periodically (via systemd timer or cron)

set -o pipefail

# Configuration
GITHUB_REPO="hummingbird-labs-dev/edge"
GITHUB_BRANCH="main"
CADDYFILE_RAW_URL="https://raw.githubusercontent.com/${GITHUB_REPO}/${GITHUB_BRANCH}/Caddyfile"
LOCAL_CADDYFILE_PATH="/etc/caddy/Caddyfile"
LOCAL_CADDYFILE_BACKUP="${LOCAL_CADDYFILE_PATH}.backup"
LOCAL_CADDYFILE_TEMP="/tmp/Caddyfile.tmp.$$"
CADDY_ENV_PATH="/etc/caddy/caddy.env"
CADDY_SERVICE_NAME="caddy"
LOG_FILE="/var/log/caddy-pull-agent.log"
LOCK_FILE="/run/caddy-pull-agent.lock"

# Logging functions
log_info() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] INFO: $*" | tee -a "$LOG_FILE"
}

log_error() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] ERROR: $*" | tee -a "$LOG_FILE" >&2
}

log_debug() {
    if [[ "${DEBUG:-0}" == "1" ]]; then
        echo "[$(date +'%Y-%m-%d %H:%M:%S')] DEBUG: $*" | tee -a "$LOG_FILE"
    fi
}

# Cleanup temporary files on exit
cleanup() {
    rm -f "$LOCAL_CADDYFILE_TEMP"
    rm -f "$LOCK_FILE"
}

trap cleanup EXIT

# Acquire lock to prevent concurrent runs
acquire_lock() {
    if [[ -f "$LOCK_FILE" ]]; then
        local lock_age=$(($(date +%s) - $(stat -f%m "$LOCK_FILE" 2>/dev/null || date +%s)))
        if [[ $lock_age -lt 300 ]]; then
            log_error "Another instance is running (lock file exists)"
            return 1
        else
            log_info "Removing stale lock file"
            rm -f "$LOCK_FILE"
        fi
    fi
    touch "$LOCK_FILE" || return 1
    return 0
}

# Fetch the latest Caddyfile from GitHub
fetch_caddyfile() {
    log_info "Fetching latest Caddyfile from GitHub..."
    
    if ! curl -f -s -o "$LOCAL_CADDYFILE_TEMP" "$CADDYFILE_RAW_URL"; then
        log_error "Failed to fetch Caddyfile from $CADDYFILE_RAW_URL"
        return 1
    fi
    
    log_info "Successfully fetched Caddyfile"
    return 0
}

# Compare with existing Caddyfile
caddyfile_changed() {
    if [[ ! -f "$LOCAL_CADDYFILE_PATH" ]]; then
        log_info "No existing Caddyfile found, treating as changed"
        return 0
    fi
    
    if diff -q "$LOCAL_CADDYFILE_TEMP" "$LOCAL_CADDYFILE_PATH" > /dev/null; then
        log_info "Caddyfile has not changed"
        return 1
    fi
    
    log_info "Caddyfile has changed"
    return 0
}

# Validate the Caddyfile
validate_caddyfile() {
    log_info "Validating Caddyfile..."
    
    if [[ ! -f "$CADDY_ENV_PATH" ]]; then
        log_error "Caddy environment file not found at $CADDY_ENV_PATH"
        return 1
    fi
    
    if ! caddy validate --config "$LOCAL_CADDYFILE_TEMP" --envfile "$CADDY_ENV_PATH" > /dev/null 2>&1; then
        log_error "Caddyfile validation failed"
        caddy validate --config "$LOCAL_CADDYFILE_TEMP" --envfile "$CADDY_ENV_PATH" >> "$LOG_FILE" 2>&1
        return 1
    fi
    
    log_info "Caddyfile validation successful"
    return 0
}

# Backup current Caddyfile and deploy new one
deploy_caddyfile() {
    log_info "Deploying new Caddyfile..."
    
    # Backup current Caddyfile if it exists
    if [[ -f "$LOCAL_CADDYFILE_PATH" ]]; then
        if ! cp "$LOCAL_CADDYFILE_PATH" "$LOCAL_CADDYFILE_BACKUP"; then
            log_error "Failed to backup current Caddyfile"
            return 1
        fi
        log_debug "Backed up previous Caddyfile to $LOCAL_CADDYFILE_BACKUP"
    fi
    
    # Copy new Caddyfile
    if ! cp "$LOCAL_CADDYFILE_TEMP" "$LOCAL_CADDYFILE_PATH"; then
        log_error "Failed to deploy new Caddyfile"
        return 1
    fi
    
    # Ensure proper permissions
    chmod 644 "$LOCAL_CADDYFILE_PATH"
    
    log_info "Successfully deployed new Caddyfile"
    return 0
}

# Reload Caddy service
reload_caddy() {
    log_info "Reloading Caddy service..."
    
    if ! systemctl reload "$CADDY_SERVICE_NAME"; then
        log_error "Failed to reload Caddy service"
        
        # Attempt to restore from backup
        if [[ -f "$LOCAL_CADDYFILE_BACKUP" ]]; then
            log_info "Restoring from backup due to reload failure"
            cp "$LOCAL_CADDYFILE_BACKUP" "$LOCAL_CADDYFILE_PATH"
            systemctl reload "$CADDY_SERVICE_NAME" || log_error "Failed to reload Caddy after restore"
        fi
        
        return 1
    fi
    
    log_info "Successfully reloaded Caddy service"
    return 0
}

# Main execution
main() {
    log_info "Starting Caddy Pull Agent"
    
    # Acquire lock
    if ! acquire_lock; then
        log_error "Failed to acquire lock, exiting"
        exit 1
    fi
    
    # Fetch latest Caddyfile
    if ! fetch_caddyfile; then
        log_error "Failed to fetch Caddyfile, aborting"
        exit 1
    fi
    
    # Check if file changed
    if ! caddyfile_changed; then
        log_info "No changes detected, exiting"
        exit 0
    fi
    
    # Validate new Caddyfile
    if ! validate_caddyfile; then
        log_error "Validation failed, aborting deployment"
        exit 1
    fi
    
    # Deploy and reload
    if ! deploy_caddyfile; then
        log_error "Deployment failed, exiting"
        exit 1
    fi
    
    if ! reload_caddy; then
        log_error "Reload failed, exiting"
        exit 1
    fi
    
    log_info "Caddy Pull Agent completed successfully"
    exit 0
}

main "$@"
