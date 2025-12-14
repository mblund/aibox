{ pkgs, ... }:

{
  programs.tmux = {
    enable = true;
    shell = "${pkgs.zsh}/bin/zsh";
    terminal = "screen-256color";
    historyLimit = 10000;
    escapeTime = 0;
    baseIndex = 1;
    
    extraConfig = ''
      # Mouse support
      set -g mouse on
      
      # Better splits (use | and - for splits)
      bind | split-window -h -c "#{pane_current_path}"
      bind - split-window -v -c "#{pane_current_path}"
      
      # Easy pane navigation
      bind h select-pane -L
      bind j select-pane -D
      bind k select-pane -U
      bind l select-pane -R
      
      # Resize panes with arrow keys
      bind -r Left resize-pane -L 5
      bind -r Right resize-pane -R 5
      bind -r Up resize-pane -U 5
      bind -r Down resize-pane -D 5
      
      # Reload config
      bind r source-file ~/.tmux.conf \; display "Config reloaded!"
      
      # Status bar
      set -g status-position bottom
      set -g status-style 'bg=colour235 fg=colour255'
      set -g status-left '#[fg=colour196,bold][AIBOX] '
      set -g status-left-length 20
      set -g status-right '#[fg=colour244]%H:%M '
      set -g status-right-length 50
      
      # Window status
      setw -g window-status-current-style 'fg=colour255 bg=colour238 bold'
      setw -g window-status-current-format ' #I:#W '
      setw -g window-status-style 'fg=colour250'
      setw -g window-status-format ' #I:#W '
      
      # Pane borders
      set -g pane-border-style 'fg=colour238'
      set -g pane-active-border-style 'fg=colour196'
    '';
  };
}
