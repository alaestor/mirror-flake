{ buildGoModule }:

buildGoModule {
  pname = "stream";
  version = "0.1.0";
  src = ./.;
  vendorHash = null;
  env.CGO_ENABLED = "0";
  meta.mainProgram = "stream";
}
