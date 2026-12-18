{
  administrative = import ./administrative;
  ssh-client = import ./ssh-client;
  ssh-host = import ./ssh-host;
  ssh-initrd.lanser = builtins.readFile ./ssh-host/ssh_host_ed25519_key_lanser_initrd.pub;
  ssh-host-vm = import ./ssh-host-vm;
}
