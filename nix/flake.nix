{
  description = "Sandbox user home-manager configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, home-manager, ... }:
    let
      # Change this if using Intel Mac
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      homeConfigurations."aibox" = home-manager.lib.homeManagerConfiguration {
        inherit pkgs;

        modules = [
          ./modules/packages.nix
          ./modules/shell.nix
          ./modules/tmux.nix
          ./modules/git.nix
          
          # Base config
          {
            home.username = "aibox";
            home.homeDirectory = "/Users/aibox";
            home.stateVersion = "24.05";
            
            programs.home-manager.enable = true;
          }
        ];
      };
    };
}
