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
  # Claude Code (installed via npm on activation)
  # =========================================================
  home.activation.installClaudeCode = lib.hm.dag.entryAfter ["writeBoundary"] ''
    export PATH="${pkgs.nodejs_22}/bin:$PATH"
    if ! command -v claude &>/dev/null; then
      $DRY_RUN_CMD npm install -g @anthropic-ai/claude-code
    fi
  '';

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
