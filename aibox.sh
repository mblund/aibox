#!/bin/bash
set -euo pipefail

# Configuration
SANDBOX_USER="${SANDBOX_USER:-aibox}"
SANDBOX_UID="${SANDBOX_UID:-510}"
SHARED_DIR="${SHARED_DIR:-/Users/Shared/code}"
SHARE_GROUP="codeshare"
SHARE_GID="1010"

# Determine script location (resolve symlinks)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
REPO_DIR="${REPO_DIR:-$SCRIPT_DIR/nix}"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }
die()   { error "$*"; exit 1; }

# Track if we're in the middle of user creation for cleanup
CREATION_IN_PROGRESS=false
USER_CREATED=false

cleanup_on_interrupt() {
    if [[ "$CREATION_IN_PROGRESS" == "true" ]]; then
        echo ""
        warn "Interrupted! Cleaning up partial creation..."
        
        # Remove user and home
        if [[ "$USER_CREATED" == "true" ]]; then
            dscl . -delete /Users/"$SANDBOX_USER" 2>/dev/null || true
            rm -rf /Users/"$SANDBOX_USER" 2>/dev/null || true
        fi
        
        # Remove SSH deny entry
        local sshd_config="/etc/ssh/sshd_config.d/sandbox-deny.conf"
        if [[ -f "$sshd_config" ]]; then
            sed -i '' "/DenyUsers $SANDBOX_USER/d" "$sshd_config" 2>/dev/null || true
            [[ -s "$sshd_config" ]] || rm -f "$sshd_config" 2>/dev/null || true
        fi
        
        # Remove from groups
        dseditgroup -o edit -d "$SANDBOX_USER" -t user "$SHARE_GROUP" 2>/dev/null || true
        
        info "Cleanup complete. Run 'sudo $0 create' to start fresh."
    fi
    exit 1
}

trap cleanup_on_interrupt INT TERM

require_root() {
    [[ $EUID -eq 0 ]] || die "This script must be run as root (use sudo)"
}

user_exists() {
    dscl . -read /Users/"$SANDBOX_USER" &>/dev/null
}

group_exists() {
    dscl . -read /Groups/"$SHARE_GROUP" &>/dev/null
}

# =============================================================================
# CREATE
# =============================================================================
create_user() {
    info "Creating sandbox user: $SANDBOX_USER"
    
    if user_exists; then
        warn "User $SANDBOX_USER already exists, skipping creation"
    else
        dscl . -create /Users/"$SANDBOX_USER"
        dscl . -create /Users/"$SANDBOX_USER" UserShell /bin/zsh
        dscl . -create /Users/"$SANDBOX_USER" RealName "Sandbox User"
        dscl . -create /Users/"$SANDBOX_USER" UniqueID "$SANDBOX_UID"
        dscl . -create /Users/"$SANDBOX_USER" PrimaryGroupID 20  # staff
        dscl . -create /Users/"$SANDBOX_USER" NFSHomeDirectory /Users/"$SANDBOX_USER"
        
        USER_CREATED=true
        
        # Disable password login (only accessible via sudo su)
        dscl . -create /Users/"$SANDBOX_USER" Password "*"
        
        # Create home directory
        mkdir -p /Users/"$SANDBOX_USER"
        chown "$SANDBOX_USER":staff /Users/"$SANDBOX_USER"
        chmod 750 /Users/"$SANDBOX_USER"
        
        info "User created (use 'sudo su - $SANDBOX_USER' to enter)"
    fi
}

configure_security() {
    info "Configuring security restrictions"
    
    # Block GUI login - ensure login window group exists and user is not in it
    if ! dseditgroup -o checkmember -m "$SANDBOX_USER" com.apple.access_loginwindow &>/dev/null; then
        info "User already blocked from GUI login"
    else
        dseditgroup -o edit -d "$SANDBOX_USER" -t user com.apple.access_loginwindow 2>/dev/null || true
        info "Blocked GUI login"
    fi
    
    # Block SSH access
    local sshd_config="/etc/ssh/sshd_config.d/sandbox-deny.conf"
    mkdir -p /etc/ssh/sshd_config.d
    if [[ -f "$sshd_config" ]] && grep -q "$SANDBOX_USER" "$sshd_config"; then
        info "SSH already blocked"
    else
        echo "DenyUsers $SANDBOX_USER" >> "$sshd_config"
        info "Blocked SSH access"
    fi
    
    # Ensure not in admin group
    if dseditgroup -o checkmember -m "$SANDBOX_USER" admin &>/dev/null; then
        dseditgroup -o edit -d "$SANDBOX_USER" -t user admin
        warn "Removed user from admin group"
    fi
    
    # Ensure no sudo access (check sudoers)
    if grep -r "$SANDBOX_USER" /etc/sudoers /etc/sudoers.d/ 2>/dev/null; then
        warn "Found $SANDBOX_USER in sudoers files - remove manually!"
    fi
}

setup_shared_directory() {
    info "Setting up shared directory: $SHARED_DIR"
    
    local main_user="$SUDO_USER"
    [[ -n "$main_user" ]] || die "Could not determine main user (run with sudo, not as root)"
    
    # Create share group
    if group_exists; then
        info "Group $SHARE_GROUP already exists"
    else
        dscl . -create /Groups/"$SHARE_GROUP"
        dscl . -create /Groups/"$SHARE_GROUP" PrimaryGroupID "$SHARE_GID"
        info "Created group $SHARE_GROUP"
    fi
    
    # Add users to group
    for user in "$main_user" "$SANDBOX_USER"; do
        if dseditgroup -o checkmember -m "$user" "$SHARE_GROUP" &>/dev/null; then
            info "$user already in $SHARE_GROUP"
        else
            dseditgroup -o edit -a "$user" -t user "$SHARE_GROUP"
            info "Added $user to $SHARE_GROUP"
        fi
    done
    
    # Create and configure directory
    mkdir -p "$SHARED_DIR"
    chown "$main_user":"$SHARE_GROUP" "$SHARED_DIR"
    chmod 2775 "$SHARED_DIR"  # setgid
    
    # Set ACL for new files to inherit group permissions
    chmod +a "group:$SHARE_GROUP allow read,write,execute,delete,file_inherit,directory_inherit" "$SHARED_DIR" 2>/dev/null || \
        warn "Could not set ACL (may already exist)"
    
    info "Shared directory configured"
}

setup_symlinks() {
    info "Setting up symlinks to repo config"
    
    local main_user="$SUDO_USER"
    [[ -n "$main_user" ]] || die "Could not determine main user"
    
    # Verify repo exists
    if [[ ! -d "$REPO_DIR" ]]; then
        warn "Repo directory $REPO_DIR does not exist yet"
        warn "After cloning, re-run: sudo $0 create"
        return 0
    fi
    
    # Grant sandbox user traversal access to repo
    local main_home="/Users/$main_user"
    
    info "Granting traversal access to $REPO_DIR"
    
    # Build list of directories that need traversal permissions
    # Walk from REPO_DIR up to (and including) main_home
    local current_dir="$REPO_DIR"
    local dirs_to_chmod=()
    
    while [[ "$current_dir" != "/" ]]; do
        current_dir="$(dirname "$current_dir")"
        # Include main_home and everything under it
        if [[ "$current_dir" == "$main_home"* || "$current_dir" == "$main_home" ]]; then
            dirs_to_chmod+=("$current_dir")
        fi
        [[ "$current_dir" == "$main_home" ]] && break
    done
    
    # Grant execute (traverse) on path to repo
    for dir in "${dirs_to_chmod[@]}"; do
        chmod +a "$SANDBOX_USER allow execute" "$dir" 2>/dev/null || \
            chmod o+x "$dir" 2>/dev/null || true
    done
    
    # Grant read+execute on repo itself
    chmod +a "$SANDBOX_USER allow read,execute" "$REPO_DIR" 2>/dev/null || \
        chmod o+rx "$REPO_DIR"
    
    # Recursively allow read on repo contents
    chmod -R +a "$SANDBOX_USER allow read,execute" "$REPO_DIR" 2>/dev/null || \
        chmod -R o+rX "$REPO_DIR"
    
    # Create symlink: ~/.config/home-manager -> repo
    local sandbox_home="/Users/$SANDBOX_USER"
    mkdir -p "$sandbox_home/.config"
    rm -rf "$sandbox_home/.config/home-manager"
    ln -sf "$REPO_DIR" "$sandbox_home/.config/home-manager"
    chown -h "$SANDBOX_USER":staff "$sandbox_home/.config/home-manager"
    chown "$SANDBOX_USER":staff "$sandbox_home/.config"
    
    info "Linked ~/.config/home-manager -> $REPO_DIR"
}

run_as_sandbox() {
    # Run a command as the sandbox user with Nix environment loaded
    su - "$SANDBOX_USER" -c "$1"
}

setup_nix_environment() {
    info "Setting up Nix environment"
    
    # Verify flake.nix exists before proceeding
    if [[ ! -f "$REPO_DIR/flake.nix" ]]; then
        warn "No flake.nix found in $REPO_DIR"
        warn "Create one and run: sudo $0 setup-nix"
        return 0
    fi
    
    info "Applying home-manager configuration (includes Claude Code)..."
    # Source Nix environment and run home-manager as sandbox user
    run_as_sandbox "source /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh && nix --extra-experimental-features 'nix-command flakes' run home-manager -- switch --flake ~/.config/home-manager"
    
    info "Nix environment setup complete"
}

print_aliases() {
    echo ""
    info "Add this alias to your ~/.zshrc:"
    echo ""
    cat << EOF
# Sandbox shortcut
alias sandbox='sudo su - $SANDBOX_USER'
EOF
    echo ""
    info "Then run: source ~/.zshrc"
}

do_create() {
    require_root
    
    # Check for Nix first, before creating anything
    if [[ ! -d "/nix" ]]; then
        die "Nix is not installed. Please install it first:\n\n  curl -L https://nixos.org/nix/install | sh\n\nThen re-run: sudo $0 create"
    fi
    
    CREATION_IN_PROGRESS=true
    
    info "=== Creating sandbox environment ==="
    echo ""
    
    create_user
    configure_security
    setup_shared_directory
    setup_symlinks
    setup_nix_environment
    print_aliases
    
    CREATION_IN_PROGRESS=false
    
    echo ""
    info "=== Setup complete ==="
    info "Enter sandbox with: sudo $0 enter"
}

# =============================================================================
# DELETE
# =============================================================================
do_delete() {
    require_root
    
    warn "=== Deleting sandbox environment ==="
    echo ""
    
    # Confirm
    read -p "Delete user '$SANDBOX_USER' and home directory? [y/N] " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]] || die "Aborted"
    
    # Kill any running processes
    info "Killing any processes owned by $SANDBOX_USER"
    pkill -u "$SANDBOX_USER" 2>/dev/null || true
    sleep 1
    pkill -9 -u "$SANDBOX_USER" 2>/dev/null || true
    
    # Delete user
    if user_exists; then
        dscl . -delete /Users/"$SANDBOX_USER"
        info "Deleted user record"
    else
        warn "User $SANDBOX_USER does not exist"
    fi
    
    # Delete home directory
    if [[ -d /Users/"$SANDBOX_USER" ]]; then
        rm -rf /Users/"$SANDBOX_USER"
        info "Deleted home directory"
    fi
    
    # Remove from SSH deny list
    local sshd_config="/etc/ssh/sshd_config.d/sandbox-deny.conf"
    if [[ -f "$sshd_config" ]]; then
        sed -i '' "/DenyUsers $SANDBOX_USER/d" "$sshd_config"
        # Remove file if empty
        [[ -s "$sshd_config" ]] || rm -f "$sshd_config"
        info "Removed SSH deny rule"
    fi
    
    # Remove from codeshare group (group itself kept)
    if group_exists && dseditgroup -o checkmember -m "$SANDBOX_USER" "$SHARE_GROUP" &>/dev/null; then
        dseditgroup -o edit -d "$SANDBOX_USER" -t user "$SHARE_GROUP" 2>/dev/null || true
    fi
    
    echo ""
    warn "=== Deletion complete ==="
    warn "Shared directory $SHARED_DIR was NOT deleted (contains your code)"
    warn "Run '$0 create' to recreate the sandbox user"
}

# =============================================================================
# STATUS
# =============================================================================
do_status() {
    echo "=== Sandbox Status ==="
    echo ""
    
    echo "User: $SANDBOX_USER"
    if user_exists; then
        echo "  Exists: yes"
        echo "  UID: $(dscl . -read /Users/$SANDBOX_USER UniqueID 2>/dev/null | awk '{print $2}')"
        echo "  Shell: $(dscl . -read /Users/$SANDBOX_USER UserShell 2>/dev/null | awk '{print $2}')"
        echo "  Home: $(dscl . -read /Users/$SANDBOX_USER NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
        
        # Check if running
        if pgrep -u "$SANDBOX_USER" &>/dev/null; then
            echo "  Processes: running"
            echo "    $(pgrep -u "$SANDBOX_USER" | wc -l | tr -d ' ') process(es)"
        else
            echo "  Processes: none"
        fi
        
        # Check tmux (requires sudo since password is disabled)
        if [[ $EUID -eq 0 ]]; then
            if su - "$SANDBOX_USER" -c "tmux has-session -t work" 2>/dev/null; then
                echo "  Tmux session: active"
            else
                echo "  Tmux session: none"
            fi
        else
            echo "  Tmux session: (run with sudo to check)"
        fi
    else
        echo "  Exists: no"
    fi
    
    echo ""
    echo "Shared directory: $SHARED_DIR"
    if [[ -d "$SHARED_DIR" ]]; then
        echo "  Exists: yes"
        echo "  Permissions: $(stat -f '%Sp %Su:%Sg' "$SHARED_DIR")"
        echo "  Contents: $(find "$SHARED_DIR" -maxdepth 1 -mindepth 1 | wc -l | tr -d ' ') items"
    else
        echo "  Exists: no"
    fi
    
    echo ""
    echo "Share group: $SHARE_GROUP"
    if group_exists; then
        echo "  Exists: yes"
        echo "  Members: $(dscl . -read /Groups/$SHARE_GROUP GroupMembership 2>/dev/null | cut -d' ' -f2- || echo 'none')"
    else
        echo "  Exists: no"
    fi
    
    echo ""
    echo "Security:"
    if [[ -f /etc/ssh/sshd_config.d/sandbox-deny.conf ]] && grep -q "$SANDBOX_USER" /etc/ssh/sshd_config.d/sandbox-deny.conf 2>/dev/null; then
        echo "  SSH blocked: yes"
    else
        echo "  SSH blocked: no"
    fi
    
    echo ""
    echo "Repo symlinks:"
    echo "  Repo: $REPO_DIR"
    if [[ -d "$REPO_DIR" ]]; then
        echo "    Exists: yes"
    else
        echo "    Exists: no"
    fi
    local hm_link="/Users/$SANDBOX_USER/.config/home-manager"
    if [[ -L "$hm_link" ]]; then
        echo "  ~/.config/home-manager: -> $(readlink "$hm_link")"
    else
        echo "  ~/.config/home-manager: not linked"
    fi
    
    echo ""
    echo "Nix:"
    if [[ -d "/nix" ]]; then
        echo "  Installed: yes"
        if [[ $EUID -eq 0 ]]; then
            if su - "$SANDBOX_USER" -c "source /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh 2>/dev/null && command -v home-manager" &>/dev/null; then
                echo "  home-manager: installed"
            else
                echo "  home-manager: not installed"
            fi
            if su - "$SANDBOX_USER" -c "source /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh 2>/dev/null && export PATH=\"\$HOME/.nix-profile/bin:\$PATH\" && command -v claude" &>/dev/null; then
                echo "  claude-code: installed"
            else
                echo "  claude-code: not installed"
            fi
        else
            echo "  home-manager: (run with sudo to check)"
            echo "  claude-code: (run with sudo to check)"
        fi
    else
        echo "  Installed: no"
    fi
}

# =============================================================================
# CLEAN (full cleanup - removes everything including shared dir)
# =============================================================================
do_clean() {
    require_root
    
    warn "=== Full cleanup ==="
    echo "This will remove:"
    echo "  - User '$SANDBOX_USER' and home directory"
    echo "  - Shared directory $SHARED_DIR"
    echo "  - Group '$SHARE_GROUP'"
    echo "  - SSH deny rules"
    echo "  - ACLs on repo path"
    echo ""
    echo "This will NOT remove:"
    echo "  - Nix (/nix) - remove manually if needed"
    echo ""
    
    read -p "Are you sure? [y/N] " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]] || die "Aborted"
    
    # Kill processes
    info "Killing any processes owned by $SANDBOX_USER"
    pkill -u "$SANDBOX_USER" 2>/dev/null || true
    sleep 1
    pkill -9 -u "$SANDBOX_USER" 2>/dev/null || true
    
    # Remove user
    if user_exists; then
        dscl . -delete /Users/"$SANDBOX_USER"
        info "Deleted user record"
    fi
    
    # Remove home directory
    if [[ -d /Users/"$SANDBOX_USER" ]]; then
        rm -rf /Users/"$SANDBOX_USER"
        info "Deleted home directory"
    fi
    
    # Remove SSH deny
    local sshd_config="/etc/ssh/sshd_config.d/sandbox-deny.conf"
    if [[ -f "$sshd_config" ]]; then
        sed -i '' "/DenyUsers $SANDBOX_USER/d" "$sshd_config"
        [[ -s "$sshd_config" ]] || rm -f "$sshd_config"
        info "Removed SSH deny rule"
    fi
    
    # Remove shared directory
    if [[ -d "$SHARED_DIR" ]]; then
        rm -rf "$SHARED_DIR"
        info "Deleted shared directory"
    fi
    
    # Remove group
    if group_exists; then
        # First remove all members
        local members
        members=$(dscl . -read /Groups/"$SHARE_GROUP" GroupMembership 2>/dev/null | cut -d' ' -f2- || true)
        for member in $members; do
            dseditgroup -o edit -d "$member" -t user "$SHARE_GROUP" 2>/dev/null || true
        done
        dscl . -delete /Groups/"$SHARE_GROUP"
        info "Deleted group $SHARE_GROUP"
    fi
    
    # Note about ACLs - they're harmless if left behind
    info "Note: ACLs on repo path left in place (harmless)"
    
    echo ""
    warn "=== Full cleanup complete ==="
    info "Run 'sudo $0 create' to start fresh"
}

# =============================================================================
# SETUP-NIX (re-run Nix setup only)
# =============================================================================
do_setup_nix() {
    require_root
    
    if ! user_exists; then
        die "User $SANDBOX_USER does not exist. Run '$0 create' first."
    fi
    
    info "=== Re-running Nix setup ==="
    echo ""
    
    setup_nix_environment
    
    echo ""
    info "=== Nix setup complete ==="
}

# =============================================================================
# ENTER (enter sandbox via tmux)
# =============================================================================
do_enter() {
    require_root
    
    if ! user_exists; then
        die "User $SANDBOX_USER does not exist. Run '$0 create' first."
    fi
    
    # Just drop into the sandbox shell
    # The shell config (from nix) handles tmux auto-attach
    exec su - "$SANDBOX_USER"
}

# =============================================================================
# MAIN
# =============================================================================
usage() {
    cat << EOF
Usage: $0 <command>

Commands:
  create        Create sandbox user, configure security, setup home-manager
  enter         Enter sandbox (tmux session)
  delete        Delete sandbox user (preserves shared directory and group)
  clean         Full cleanup - removes user, shared dir, group, everything
  setup-nix     Re-run home-manager setup (after editing flake.nix)
  status        Show current status
  help          Show this help

Prerequisite:
  Nix must be installed first: curl -L https://nixos.org/nix/install | sh

Environment variables:
  SANDBOX_USER  Username (default: aibox)
  SANDBOX_UID   User ID (default: 510)
  SHARED_DIR    Shared directory path (default: /Users/Shared/code)
  REPO_DIR      Nix config directory (default: <script_dir>/nix)

Examples:
  sudo $0 create
  sudo $0 enter        # enter sandbox tmux session
  sudo $0 delete       # reset user, keep shared code
  sudo $0 clean        # remove everything
  sudo $0 setup-nix    # after editing flake.nix
  $0 status
EOF
}

case "${1:-}" in
    create)       do_create ;;
    enter)        do_enter ;;
    delete)       do_delete ;;
    clean)        do_clean ;;
    setup-nix)    do_setup_nix ;;
    status)       do_status ;;
    help|--help|-h) usage ;;
    *)
        usage
        exit 1
        ;;
esac
