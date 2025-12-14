# Aibox

Sandboxed macOS user environment for AI-assisted coding. Runs Claude Code (or other AI tools) in an isolated user account with controlled access to specific directories.

## Features

- Separate macOS user with no password, GUI, or SSH access
- Shared directories via ACLs (files in your home) or group permissions
- Nix/home-manager for reproducible tool setup

## Prerequisites

```bash
# Install Nix (Beware!)
curl -L https://nixos.org/nix/install | sh
```

## Setup

1. Configure shared directories in `aibox.conf`:
   ```bash
   SHARED_DIRS=(
       /Users/yourname/dev/projects
   )
   ```

2. Create the environment:
   ```bash
   ./aibox.sh create
   ```

3. Add alias to `~/.zshrc`:
   ```bash
   alias aibox='sudo su - aibox'
   ```

## Usage

```bash
./aibox.sh enter    # Enter aibox (refreshes shared folder ACLs)
./aibox.sh status   # Show current status
./aibox.sh delete   # Delete user, keep shared dirs
./aibox.sh clean    # Full cleanup
./aibox.sh setup-nix  # Re-apply nix config after editing
```

Inside aibox:
- `~/shared/<dirname>` → symlinks to your configured directories
- `~/.claude` → persistent credentials (stored in first shared dir)
- `claude` → runs Claude Code via npx

## Customization

Edit `nix/modules/` to customize:
- `packages.nix` - installed tools
- `shell.nix` - zsh config, aliases
- `git.nix` - git settings

After editing, run `./aibox.sh setup-nix` to apply.

## Security Model

- Aibox can only access explicitly shared directories
- No sudo access, no admin group membership
- Home directory deleted on `./aibox.sh delete` (shared dirs preserved)
- ACLs refreshed on each `enter` for new files
