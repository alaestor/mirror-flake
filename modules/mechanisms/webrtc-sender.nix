/**
  Give WebRTC senders more room for video bursts in the host's socket send queues.
*/
{ lib, self, ... }:
let
  sendBuffer = self.lib.units.IEC.bytes.MiB 8;
in
{
  flake.modules.nixos.webrtc-sender =
    { config, ... }:
    {
      key = "flake.modules.nixos.webrtc-sender";
      options.webrtcSender.enable = lib.mkEnableOption "larger socket send buffers for WebRTC";

      # NOTE(workaround): OBS and MediaMTX can exhaust the default UDP send buffer during keyframe bursts.
      config.boot.kernel.sysctl = lib.mkIf config.webrtcSender.enable {
        "net.core.wmem_default" = lib.mkDefault sendBuffer;
        "net.core.wmem_max" = lib.mkDefault sendBuffer;
      };
    };
}
