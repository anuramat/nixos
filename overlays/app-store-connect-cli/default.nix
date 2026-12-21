{ lib, ... }:
_final: prev:
let
  # Keep the security updates scoped to this package's build and dependencies.
  go = prev.go_1_27.overrideAttrs (
    attrs: _: {
      version = "1.27.5";
      src = prev.fetchurl {
        url = "https://go.dev/dl/go${attrs.version}.src.tar.gz";
        hash = "sha256-cri6xmlmaxpycG8HA7q/iTbzFhg6/UzcR5rbKlmzR3k=";
      };
    }
  );
  openssl = prev.openssl_3_5.overrideAttrs (
    attrs: _: {
      version = "3.5.10";
      src = prev.fetchurl {
        url = "https://github.com/openssl/openssl/releases/download/openssl-${attrs.version}/openssl-${attrs.version}.tar.gz";
        hash = "sha256-gJxzAi372l3HxsaQjLg41Zy7rOYcAvTmtcvws8RWygM=";
      };
    }
  );
  inherit (prev.stdenv.hostPlatform) isDarwin;
  rev = "c1bf93502df2267a40ee82d7fca9a62a7313fcaf";
in
{
  app-store-connect-cli = (prev.buildGoModule.override { inherit go; }) {
    pname = "app-store-connect-cli";
    version = "unstable-2026-12-17";
    src = prev.fetchFromGitHub {
      owner = "rorkai";
      repo = "App-Store-Connect-CLI";
      inherit rev;
      hash = "sha256-y3uog71j6ka44GFgGx2wPfQgVPGFX2/2khIxbxb/yuM=";
    };
    vendorHash = "sha256-JWx2ONL6FDcmD8TGF8sHSAGzx4qrbxjXqzj/z6L5Bco=";
    patches = [
      ./disable-repo-config.patch
      ./workflow-run-explicit-file.patch
      ./workflow-run-read-only.patch
    ];
    subPackages = [ "." ];
    ldflags = [
      "-s"
      "-w"
      "-X main.version=unstable-${builtins.substring 0 7 rev}"
      "-X main.commit=${rev}"
    ];

    env.CGO_ENABLED = if isDarwin then "1" else "0";
    tags = lib.optional isDarwin "fido2";
    nativeBuildInputs = [ prev.makeWrapper ] ++ lib.optional isDarwin prev.pkg-config;
    buildInputs = lib.optional isDarwin (prev.libfido2.override { inherit openssl; });

    # The root test package is upstream release-engineering tests.
    doCheck = false;
    postInstall = ''
      mv "$out/bin/App-Store-Connect-CLI" "$out/bin/asc"
      wrapProgram "$out/bin/asc" \
        --set ASC_TELEMETRY_DISABLED 1 \
        --set ASC_DISABLE_REPO_CONFIG 1 \
        --set-default ASC_WEB_DONT_STORE_PASSWORD 1
    '';

    meta = {
      description = "Command-line client for the App Store Connect API";
      homepage = "https://github.com/rorkai/App-Store-Connect-CLI";
      license = lib.licenses.mit;
      mainProgram = "asc";
      platforms = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
    };
  };
}
