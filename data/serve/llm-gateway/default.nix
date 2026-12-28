{ stdenvNoCC, go }:

stdenvNoCC.mkDerivation {
  pname = "llm-gateway";
  version = "0.1.0";
  src = ./.;
  nativeBuildInputs = [ go ];
  doCheck = true;

  buildPhase = ''
    runHook preBuild
    export GOCACHE="$TMPDIR/go-cache"
    export GOPATH="$TMPDIR/go"
    export CGO_ENABLED=0
    go build -trimpath -o llm-gateway .
    runHook postBuild
  '';

  checkPhase = ''
    runHook preCheck
    export GOCACHE="$TMPDIR/go-cache"
    export GOPATH="$TMPDIR/go"
    export CGO_ENABLED=0
    go test -v ./...
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 llm-gateway "$out/bin/llm-gateway"
    runHook postInstall
  '';

  meta.mainProgram = "llm-gateway";
}
