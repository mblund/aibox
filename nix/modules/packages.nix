{ pkgs, lib, ... }:

{
  # =========================================================
  # Packages
  # =========================================================
  home.packages = with pkgs; [
    # Core tools
    coreutils
    findutils
    gnused
    gawk
    
    # Dev tools
    ripgrep
    fd
    jq
    yq
    fzf
    bat
    eza
    delta
    
    # Languages (add what you need)
    nodejs_22
    # python312
    # go
    # rustup
  ];

  # =========================================================
  # Claude Code
  # =========================================================
  # Use: npx @anthropic-ai/claude-code
  # Or create an alias in shell.nix: claude = "npx @anthropic-ai/claude-code"

  # =========================================================
  # Environment variables
  # =========================================================
  home.sessionVariables = {
    EDITOR = "vim";
    VISUAL = "vim";
    
    # Add any API keys or config here (non-sensitive only!)
    # ANTHROPIC_API_KEY = "...";  # if needed for Claude Code
  };
}
