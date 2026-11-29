{ pkgs, ... }:
{
  deepseek-harness.enableSandbox = false;

  home.packages = with pkgs; [
    chromium
    keepassxc
    lmstudio
    obsidian
  ];
}
