{ pkgs, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./headless.nix
    ./audio.nix
    ./pkgs/battery-monitor/module.nix
    ./pkgs/bluetooth-address/module.nix
    ./camera.nix
    ./charging.nix
    ./power.nix
    ./qualcomm.nix
    ./usb-network.nix
  ];

  hardware.oneplus6-headless = {
    enable = true;
    screenBlankTimeout = 30;
  };

  hardware.oneplus6-charging = {
    bypassOnBoot = true;
    lowerThreshold = 40;
    upperThreshold = 50;
  };

  networking = {
    hostName = "oneplus6";
    networkmanager.enable = true;
    networkmanager.wifi.macAddress = "stable";
    modemmanager.enable = false;
  };
  services.avahi = {
    enable = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
    };
    openFirewall = true;
  };
  services.openssh.settings = {
    PasswordAuthentication = true;
    KbdInteractiveAuthentication = false;
    PermitRootLogin = "no";
  };
  users.users.lu5je0 = {
    hashedPasswordFile = "/var/lib/nixos/secrets/oneplus6-user-password";
    openssh.authorizedKeys.keyFiles = [ ./authorized-key.pub ];
    extraGroups = [
      "video"
      "input"
      "dialout"
    ];
  };

  environment.systemPackages = [
    pkgs.gnome-console
  ];
  system.stateVersion = "26.05";
}
