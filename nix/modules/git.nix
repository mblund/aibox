{ pkgs, ... }:

{
  programs.git = {
    enable = true;
    
    # Generic sandbox identity
    userName = "Sandbox User";
    userEmail = "sandbox@localhost";
    
    extraConfig = {
      init.defaultBranch = "main";
      
      # Delta pager for better diffs
      core.pager = "delta";
      interactive.diffFilter = "delta --color-only";
      
      delta = {
        navigate = true;
        side-by-side = true;
        line-numbers = true;
      };
      
      # Useful defaults
      pull.rebase = true;
      fetch.prune = true;
      diff.colorMoved = "default";
      
      # No credential helper - intentionally locked out of push
      # All git push operations should fail (by design)
    };
    
    # Ignore common files
    ignores = [
      ".DS_Store"
      "*.swp"
      "*.swo"
      "*~"
      ".direnv"
      ".envrc"
    ];
  };

  # GitHub CLI (read-only operations only)
  programs.gh = {
    enable = true;
    settings = {
      git_protocol = "https";
    };
  };
}
