#!/bin/bash
set -euo pipefail

# Determine script location (resolve symlinks)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"

# Default configuration
AIBOX_USER="${AIBOX_USER:-aibox}"
AIBOX_UID="${AIBOX_UID:-510}"
SHARED_DIRS=()
SHARE_GROUP="codeshare"
SHARE_GID="1010"
REPO_DIR="${REPO_DIR:-$SCRIPT_DIR/nix}"

# Load config file if it exists
CONFIG_FILE="$SCRIPT_DIR/aibox.conf"
if [[ -f "$CONFIG_FILE" ]]; then
    source "$CONFIG_FILE"
fi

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

        if [[ "$USER_CREATED" == "true" ]]; then
            dscl . -delete /Users/"$AIBOX_USER" 2>/dev/null || true
            rm -rf /Users/"$AIBOX_USER" 2>/dev/null || true
        fi

        local sshd_config="/etc/ssh/sshd_config.d/aibox-deny.conf"
        if [[ -f "$sshd_config" ]]; then
            sed -i '' "/DenyUsers $AIBOX_USER/d" "$sshd_config" 2>/dev/null || true
            [[ -s "$sshd_config" ]] || rm -f "$sshd_config" 2>/dev/null || true
        fi

        dseditgroup -o edit -d "$AIBOX_USER" -t user "$SHARE_GROUP" 2>/dev/null || true
        rm -f /etc/sudoers.d/aibox 2>/dev/null || true

        info "Cleanup complete. Run '$0 create' to start fresh."
    fi
    exit 1
}

trap cleanup_on_interrupt INT TERM

require_root() {
    [[ $EUID -eq 0 ]] || die "This command must be run as root (use sudo)"
}

elevate_if_needed() {
    if [[ $EUID -ne 0 ]]; then
        exec sudo "$0" "$@"
    fi
}

user_exists() {
    dscl . -read /Users/"$AIBOX_USER" &>/dev/null
}

group_exists() {
    dscl . -read /Groups/"$SHARE_GROUP" &>/dev/null
}

check_shared_dirs() {
    if [[ ${#SHARED_DIRS[@]} -eq 0 ]]; then
        echo ""
        warn "No shared directories configured!"
        echo ""
        echo "Please add at least one directory to share with aibox."
        echo "Edit: $CONFIG_FILE"
        echo ""
        echo "Example:"
        echo "  SHARED_DIRS=("
        echo "      /Users/$(whoami)/dev/projects"
        echo "  )"
        echo ""
        die "Configure SHARED_DIRS and re-run: $0 create"
    fi
}

# =============================================================================
# CREATE
# =============================================================================
create_user() {
    info "Creating aibox user: $AIBOX_USER"

    local aibox_home="/Users/$AIBOX_USER"

    if user_exists; then
        warn "User $AIBOX_USER already exists, skipping creation"
    else
        dscl . -create /Users/"$AIBOX_USER"
        dscl . -create /Users/"$AIBOX_USER" UserShell /bin/zsh
        dscl . -create /Users/"$AIBOX_USER" RealName "Aibox User"
        dscl . -create /Users/"$AIBOX_USER" UniqueID "$AIBOX_UID"
        dscl . -create /Users/"$AIBOX_USER" PrimaryGroupID 20  # staff
        dscl . -create /Users/"$AIBOX_USER" NFSHomeDirectory "$aibox_home"

        USER_CREATED=true

        # Disable password login (only accessible via sudo su)
        dscl . -create /Users/"$AIBOX_USER" Password "*"

        # Create home directory
        mkdir -p "$aibox_home"
        chown "$AIBOX_USER":staff "$aibox_home"
        chmod 750 "$aibox_home"

        info "User created"
    fi
}

configure_security() {
    info "Configuring security restrictions"

    local main_user="$SUDO_USER"
    [[ -n "$main_user" ]] || die "Could not determine main user"

    # Allow passwordless sudo for entering aibox
    local sudoers_file="/etc/sudoers.d/aibox"
    echo "$main_user ALL=(root) NOPASSWD: /usr/bin/su - $AIBOX_USER" > "$sudoers_file"
    chmod 440 "$sudoers_file"
    info "Configured passwordless sudo for entering aibox"

    # Block GUI login - ensure login window group exists and user is not in it
    if ! dseditgroup -o checkmember -m "$AIBOX_USER" com.apple.access_loginwindow &>/dev/null; then
        info "User already blocked from GUI login"
    else
        dseditgroup -o edit -d "$AIBOX_USER" -t user com.apple.access_loginwindow 2>/dev/null || true
        info "Blocked GUI login"
    fi

    # Block SSH access
    local sshd_config="/etc/ssh/sshd_config.d/aibox-deny.conf"
    mkdir -p /etc/ssh/sshd_config.d
    if [[ -f "$sshd_config" ]] && grep -q "$AIBOX_USER" "$sshd_config"; then
        info "SSH already blocked"
    else
        echo "DenyUsers $AIBOX_USER" >> "$sshd_config"
        info "Blocked SSH access"
    fi

    if dseditgroup -o checkmember -m "$AIBOX_USER" admin &>/dev/null; then
        dseditgroup -o edit -d "$AIBOX_USER" -t user admin
        warn "Removed user from admin group"
    fi
}

setup_share_group() {
    info "Setting up share group"

    local main_user="$SUDO_USER"
    [[ -n "$main_user" ]] || die "Could not determine main user"

    # Create share group
    if group_exists; then
        info "Group $SHARE_GROUP already exists"
    else
        dscl . -create /Groups/"$SHARE_GROUP"
        dscl . -create /Groups/"$SHARE_GROUP" PrimaryGroupID "$SHARE_GID"
        info "Created group $SHARE_GROUP"
    fi

    # Add users to group
    for user in "$main_user" "$AIBOX_USER"; do
        if dseditgroup -o checkmember -m "$user" "$SHARE_GROUP" &>/dev/null; then
            info "$user already in $SHARE_GROUP"
        else
            dseditgroup -o edit -a "$user" -t user "$SHARE_GROUP"
            info "Added $user to $SHARE_GROUP"
        fi
    done
}

setup_shared_directory_permissions() {
    local dir="$1"
    local main_user="$SUDO_USER"
    local main_home="/Users/$main_user"

    info "Configuring permissions: $dir"
    
    mkdir -p "$dir"
    
    if [[ "$dir" == "$main_home"* ]]; then
        info "  Using ACLs (inside home directory)"
        
        local current_dir="$dir"
        while [[ "$current_dir" != "$main_home" && "$current_dir" != "/" ]]; do
            current_dir="$(dirname "$current_dir")"
            if [[ "$current_dir" == "$main_home"* || "$current_dir" == "$main_home" ]]; then
                sudo -u "$main_user" chmod +a "$AIBOX_USER allow execute" "$current_dir" 2>/dev/null || true
            fi
        done
        
        sudo -u "$main_user" chmod -R +a "$AIBOX_USER allow read,write,execute,delete,append,readattr,writeattr,readextattr,writeextattr,readsecurity,list,search,add_file,add_subdirectory,delete_child,file_inherit,directory_inherit" "$dir" 2>/dev/null || true
    else
        info "  Using group permissions"
        chown "$main_user":"$SHARE_GROUP" "$dir"
        chmod 2775 "$dir"
        chmod +a "group:$SHARE_GROUP allow read,write,execute,delete,file_inherit,directory_inherit" "$dir" 2>/dev/null || true
    fi
}

setup_shared_directories() {
    info "Setting up shared directories"

    for dir in "${SHARED_DIRS[@]}"; do
        setup_shared_directory_permissions "$dir"
    done

    info "Shared directories configured"
}

setup_shared_links() {
    local aibox_home="/Users/$AIBOX_USER"
    local shared_dir="$aibox_home/shared"
    local persist_dir="${SHARED_DIRS[0]}/.aibox"
    local main_user="$SUDO_USER"
    [[ -z "$main_user" ]] && main_user=$(stat -f '%Su' "${SHARED_DIRS[0]}")
    local main_home="/Users/$main_user"
    
    mkdir -p "$shared_dir"
    
    # Create persistent data directory for Claude credentials
    mkdir -p "$persist_dir/.claude"
    chmod 2775 "$persist_dir" "$persist_dir/.claude" 2>/dev/null || true
    
    # Create symlinks and refresh ACLs for each shared directory
    for dir in "${SHARED_DIRS[@]}"; do
        if [[ -d "$dir" ]]; then
            local link_name
            link_name=$(basename "$dir")
            local link_path="$shared_dir/$link_name"
            
            rm -rf "$link_path"
            ln -sf "$dir" "$link_path"
            chown -h "$AIBOX_USER":staff "$link_path"
            
            # Refresh ACLs on directory contents (for files added since last enter)
            if [[ "$dir" == "$main_home"* ]]; then
                sudo -u "$main_user" chmod -R +a "$AIBOX_USER allow read,write,execute,delete,append,readattr,writeattr,readextattr,writeextattr,readsecurity,list,search,add_file,add_subdirectory,delete_child,file_inherit,directory_inherit" "$dir" 2>/dev/null || true
            fi
        fi
    done
    
    # Link .claude to home for Claude Code
    rm -rf "$aibox_home/.claude"
    ln -sf "$persist_dir/.claude" "$aibox_home/.claude"
    chown -h "$AIBOX_USER":staff "$aibox_home/.claude"
    
    chown "$AIBOX_USER":staff "$shared_dir"
}

setup_nix_symlinks() {
    info "Setting up Nix config symlinks"

    local main_user="$SUDO_USER"
    [[ -n "$main_user" ]] || die "Could not determine main user"

    # Verify repo exists
    if [[ ! -d "$REPO_DIR" ]]; then
        warn "Repo directory $REPO_DIR does not exist yet"
        warn "After cloning, re-run: $0 create"
        return 0
    fi

    local main_home="/Users/$main_user"
    local aibox_home="/Users/$AIBOX_USER"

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

    # Grant execute (traverse) on path to repo - run as main user since they own these dirs
    for dir in "${dirs_to_chmod[@]}"; do
        sudo -u "$main_user" chmod +a "$AIBOX_USER allow execute" "$dir" 2>/dev/null || \
            sudo -u "$main_user" chmod o+x "$dir" 2>/dev/null || true
    done

    # Grant read+execute on repo itself - run as main user
    sudo -u "$main_user" chmod +a "$AIBOX_USER allow read,execute" "$REPO_DIR" 2>/dev/null || \
        sudo -u "$main_user" chmod o+rx "$REPO_DIR"

    # Recursively allow read on repo contents - run as main user
    sudo -u "$main_user" chmod -R +a "$AIBOX_USER allow read,execute" "$REPO_DIR" 2>/dev/null || \
        sudo -u "$main_user" chmod -R o+rX "$REPO_DIR"

    # Create symlink: ~/.config/home-manager -> repo (needs root for aibox's home)
    mkdir -p "$aibox_home/.config"
    rm -rf "$aibox_home/.config/home-manager"
    ln -sf "$REPO_DIR" "$aibox_home/.config/home-manager"
    chown -h "$AIBOX_USER":staff "$aibox_home/.config/home-manager"
    chown "$AIBOX_USER":staff "$aibox_home/.config"

    info "Linked ~/.config/home-manager -> $REPO_DIR"
}

run_as_aibox() {
    su - "$AIBOX_USER" -c "$1"
}

setup_nix_environment() {
    info "Setting up Nix environment"

    local main_user="$SUDO_USER"
    [[ -n "$main_user" ]] || die "Could not determine main user"

    local aibox_home="/Users/$AIBOX_USER"

    # Verify flake.nix exists before proceeding
    if [[ ! -f "$REPO_DIR/flake.nix" ]]; then
        warn "No flake.nix found in $REPO_DIR"
        warn "Create one and run: $0 setup-nix"
        return 0
    fi

    # Create/update flake.lock as main user (aibox can't write to REPO_DIR)
    info "Updating flake.lock..."
    sudo -u "$main_user" bash -c "cd '$REPO_DIR' && nix --extra-experimental-features 'nix-command flakes' flake update"

    info "Applying home-manager configuration..."
    # Source Nix environment and run home-manager as aibox user
    # Use path: prefix to avoid git ownership issues
    run_as_aibox "source /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh && cd $aibox_home/.config/home-manager && nix --extra-experimental-features 'nix-command flakes' run home-manager -- switch --flake 'path:.' --no-write-lock-file"

    info "Nix environment setup complete"
}

print_aliases() {
    echo ""
    info "Add this alias to your ~/.zshrc:"
    echo ""
    cat << EOF
# Aibox shortcut (passwordless)
alias aibox='sudo su - $AIBOX_USER'
EOF
    echo ""
    info "Then run: source ~/.zshrc"
}

do_create() {
    if [[ ! -d "/nix" ]]; then
        die "Nix is not installed. Please install it first:\n\n  curl -L https://nixos.org/nix/install | sh\n\nThen re-run: $0 create"
    fi

    check_shared_dirs

    CREATION_IN_PROGRESS=true

    info "=== Creating aibox environment ==="
    echo ""

    create_user
    configure_security
    setup_share_group
    setup_shared_directories
    setup_shared_links
    setup_nix_symlinks
    setup_nix_environment
    print_aliases

    CREATION_IN_PROGRESS=false

    echo ""
    info "=== Setup complete ==="
    info "Enter aibox with: $0 enter"
}

# =============================================================================
# DELETE
# =============================================================================
do_delete() {
    warn "=== Deleting aibox environment ==="
    echo ""

    # Confirm
    read -p "Delete user '$AIBOX_USER' and home directory? [y/N] " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]] || die "Aborted"

    # Kill any running processes
    info "Killing any processes owned by $AIBOX_USER"
    pkill -u "$AIBOX_USER" 2>/dev/null || true
    sleep 1
    pkill -9 -u "$AIBOX_USER" 2>/dev/null || true

    # Delete user
    if user_exists; then
        dscl . -delete /Users/"$AIBOX_USER"
        info "Deleted user record"
    else
        warn "User $AIBOX_USER does not exist"
    fi

    # Delete home directory
    if [[ -d /Users/"$AIBOX_USER" ]]; then
        rm -rf /Users/"$AIBOX_USER"
        info "Deleted home directory"
    fi

    # Remove from SSH deny list
    local sshd_config="/etc/ssh/sshd_config.d/aibox-deny.conf"
    if [[ -f "$sshd_config" ]]; then
        sed -i '' "/DenyUsers $AIBOX_USER/d" "$sshd_config"
        # Remove file if empty
        [[ -s "$sshd_config" ]] || rm -f "$sshd_config"
        info "Removed SSH deny rule"
    fi

    # Remove from codeshare group (group itself kept)
    if group_exists && dseditgroup -o checkmember -m "$AIBOX_USER" "$SHARE_GROUP" &>/dev/null; then
        dseditgroup -o edit -d "$AIBOX_USER" -t user "$SHARE_GROUP" 2>/dev/null || true
    fi

    # Remove sudoers file
    if [[ -f /etc/sudoers.d/aibox ]]; then
        rm -f /etc/sudoers.d/aibox
        info "Removed sudoers file"
    fi

    echo ""
    warn "=== Deletion complete ==="
    warn "Shared directories and persistent data were NOT deleted"
    warn "Run '$0 create' to recreate the aibox user"
}

# =============================================================================
# STATUS
# =============================================================================
do_status() {
    echo "=== Aibox Status ==="
    echo ""

    echo "User: $AIBOX_USER"
    if user_exists; then
        echo "  Exists: yes"
        echo "  UID: $(dscl . -read /Users/$AIBOX_USER UniqueID 2>/dev/null | awk '{print $2}')"
        echo "  Shell: $(dscl . -read /Users/$AIBOX_USER UserShell 2>/dev/null | awk '{print $2}')"
        echo "  Home: $(dscl . -read /Users/$AIBOX_USER NFSHomeDirectory 2>/dev/null | awk '{print $2}')"

        if pgrep -u "$AIBOX_USER" &>/dev/null; then
            echo "  Processes: running ($(pgrep -u "$AIBOX_USER" | wc -l | tr -d ' '))"
        else
            echo "  Processes: none"
        fi
    else
        echo "  Exists: no"
    fi

    echo ""
    echo "Shared directories:"
    if [[ ${#SHARED_DIRS[@]} -eq 0 ]]; then
        echo "  (none configured)"
    else
        for dir in "${SHARED_DIRS[@]}"; do
            if [[ -d "$dir" ]]; then
                echo "  $dir: exists"
            else
                echo "  $dir: missing"
            fi
        done
    fi

    local aibox_home="/Users/$AIBOX_USER"
    echo ""
    echo "Symlinks in ~/shared:"
    if [[ -d "$aibox_home/shared" ]]; then
        local found_links=false
        for link in "$aibox_home/shared"/*; do
            if [[ -L "$link" ]]; then
                echo "  $(basename "$link") -> $(readlink "$link")"
                found_links=true
            fi
        done
        if [[ "$found_links" == "false" ]]; then
            echo "  (none)"
        fi
    else
        echo "  (not created)"
    fi

    if [[ ${#SHARED_DIRS[@]} -gt 0 ]]; then
        echo ""
        echo "Persistent data (in ${SHARED_DIRS[0]}/.aibox/):"
        local persist_dir="${SHARED_DIRS[0]}/.aibox"
        echo "  .claude: $([ -d "$persist_dir/.claude" ] && echo 'exists' || echo 'missing')"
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
    if [[ -f /etc/ssh/sshd_config.d/aibox-deny.conf ]] && grep -q "$AIBOX_USER" /etc/ssh/sshd_config.d/aibox-deny.conf 2>/dev/null; then
        echo "  SSH blocked: yes"
    else
        echo "  SSH blocked: no"
    fi
    if [[ -f /etc/sudoers.d/aibox ]]; then
        echo "  Passwordless sudo: yes"
    else
        echo "  Passwordless sudo: no"
    fi

    echo ""
    echo "Nix config: $REPO_DIR"
    if [[ -d "$REPO_DIR" ]]; then
        echo "  Exists: yes"
    else
        echo "  Exists: no"
    fi
    local hm_link="$aibox_home/.config/home-manager"
    if [[ -L "$hm_link" ]]; then
        echo "  ~/.config/home-manager -> $(readlink "$hm_link")"
    else
        echo "  ~/.config/home-manager: not linked"
    fi

    echo ""
    echo "Nix:"
    if [[ -d "/nix" ]]; then
        echo "  Installed: yes"
        if [[ $EUID -eq 0 ]]; then
            if su - "$AIBOX_USER" -c "source /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh 2>/dev/null && command -v home-manager" &>/dev/null; then
                echo "  home-manager: installed"
            else
                echo "  home-manager: not installed"
            fi
        else
            echo "  home-manager: (run with sudo to check)"
        fi
    else
        echo "  Installed: no"
    fi
}

# =============================================================================
# CLEAN
# =============================================================================
do_clean() {
    warn "=== Full cleanup ==="
    echo "This will remove:"
    echo "  - User '$AIBOX_USER' and home directory"
    echo "  - Group '$SHARE_GROUP'"
    echo "  - SSH deny rules"
    echo "  - Sudoers file"
    echo ""
    echo "This will NOT remove:"
    if [[ ${#SHARED_DIRS[@]} -gt 0 ]]; then
        echo "  - Shared directories (${SHARED_DIRS[*]})"
    fi
    echo "  - Nix (/nix)"
    echo "  - ACLs on directories"
    echo ""

    read -p "Are you sure? [y/N] " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]] || die "Aborted"

    # Kill processes
    info "Killing any processes owned by $AIBOX_USER"
    pkill -u "$AIBOX_USER" 2>/dev/null || true
    sleep 1
    pkill -9 -u "$AIBOX_USER" 2>/dev/null || true

    # Remove user
    if user_exists; then
        dscl . -delete /Users/"$AIBOX_USER"
        info "Deleted user record"
    fi

    # Remove home directory
    if [[ -d /Users/"$AIBOX_USER" ]]; then
        rm -rf /Users/"$AIBOX_USER"
        info "Deleted home directory"
    fi

    # Remove SSH deny
    local sshd_config="/etc/ssh/sshd_config.d/aibox-deny.conf"
    if [[ -f "$sshd_config" ]]; then
        sed -i '' "/DenyUsers $AIBOX_USER/d" "$sshd_config"
        [[ -s "$sshd_config" ]] || rm -f "$sshd_config"
        info "Removed SSH deny rule"
    fi

    if group_exists; then
        local members
        members=$(dscl . -read /Groups/"$SHARE_GROUP" GroupMembership 2>/dev/null | cut -d' ' -f2- || true)
        for member in $members; do
            dseditgroup -o edit -d "$member" -t user "$SHARE_GROUP" 2>/dev/null || true
        done
        dscl . -delete /Groups/"$SHARE_GROUP"
        info "Deleted group $SHARE_GROUP"
    fi

    # Remove sudoers file
    if [[ -f /etc/sudoers.d/aibox ]]; then
        rm -f /etc/sudoers.d/aibox
        info "Removed sudoers file"
    fi

    # Note about ACLs - they're harmless if left behind
    info "Note: ACLs on repo path left in place (harmless)"

    echo ""
    warn "=== Full cleanup complete ==="
    info "Run '$0 create' to start fresh"
}

# =============================================================================
# SETUP-NIX
# =============================================================================
do_setup_nix() {
    if ! user_exists; then
        die "User $AIBOX_USER does not exist. Run '$0 create' first."
    fi

    info "=== Re-running Nix setup ==="
    echo ""

    setup_nix_environment

    echo ""
    info "=== Nix setup complete ==="
}

# =============================================================================
# ENTER
# =============================================================================
do_enter() {
    if ! user_exists; then
        die "User $AIBOX_USER does not exist. Run '$0 create' first."
    fi

    if [[ ${#SHARED_DIRS[@]} -eq 0 ]]; then
        die "No shared directories configured. Edit $CONFIG_FILE first."
    fi

    # Update shared links before entering (as root)
    if [[ $EUID -eq 0 ]]; then
        setup_shared_links
    else
        sudo "$0" _update-links
    fi

    # Enter as aibox user
    if [[ $EUID -ne 0 ]]; then
        exec sudo su - "$AIBOX_USER"
    fi
    exec su - "$AIBOX_USER"
}

do_update_links() {
    setup_shared_links
}

# =============================================================================
# MAIN
# =============================================================================
usage() {
    cat << EOF
Usage: $0 <command>

Commands:
  create        Create aibox user, configure security, setup home-manager
  enter         Enter aibox environment (updates shared links first)
  delete        Delete aibox user (preserves shared directories)
  clean         Full cleanup - removes user and group
  setup-nix     Re-run home-manager setup (after editing flake.nix)
  status        Show current status
  help          Show this help

Configuration:
  Edit $CONFIG_FILE to configure shared directories.

Prerequisite:
  Nix must be installed first: curl -L https://nixos.org/nix/install | sh

Examples:
  $0 create           # creates aibox environment
  $0 enter            # enter aibox environment
  $0 delete           # reset user, keep shared directories
  $0 clean            # remove user and group
  $0 setup-nix        # after editing flake.nix
  $0 status
EOF
}

case "${1:-}" in
    create)       elevate_if_needed "$@"; do_create ;;
    enter)        do_enter ;;
    delete)       elevate_if_needed "$@"; do_delete ;;
    clean)        elevate_if_needed "$@"; do_clean ;;
    setup-nix)    elevate_if_needed "$@"; do_setup_nix ;;
    status)       do_status ;;
    _update-links) require_root; do_update_links ;;
    help|--help|-h) usage ;;
    *)
        usage
        exit 1
        ;;
esac
