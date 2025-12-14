{ pkgs, ... }:

{
  # =========================================================
  # Zsh
  # =========================================================
  programs.zsh = {
    enable = true;
    enableCompletion = false;  # We handle this ourselves to avoid insecure dir warnings
    
    initExtra = ''
      # Initialize completions with -u to ignore insecure Nix directories
      autoload -Uz compinit && compinit -u
    '';
    
    shellAliases = {
      # Claude Code
      claude = "npx @anthropic-ai/claude-code";
      
      # File listing
      ll = "eza -la";
      l = "eza -l";
      la = "eza -la";
      tree = "eza --tree";
      
      # Better defaults
      cat = "bat --paging=never";
      
      # Git shortcuts
      g = "git";
      gs = "git status";
      gd = "git diff";
      gds = "git diff --staged";
      gco = "git checkout";
      gl = "git log --oneline -20";
      
      # Safety
      rm = "rm -i";
      mv = "mv -i";
      cp = "cp -i";
    };
    
    # No history to disk
    history = {
      save = 0;
      size = 1000;
    };
  };

  # =========================================================
  # Starship prompt
  # =========================================================
  programs.starship = {
    enable = true;
    settings = {
      format = "[AIBOX](bold red) $directory$git_branch$git_status$character";
      
      character = {
        success_symbol = "[➜](bold green)";
        error_symbol = "[✗](bold red)";
      };
      
      directory = {
        truncation_length = 3;
        truncate_to_repo = true;
      };
      
      git_branch = {
        symbol = " ";
      };
      
      git_status = {
        format = "[$all_status$ahead_behind]($style) ";
      };
    };
  };
}
