{
  lib,
  stdenv,
  zigPackage,
  autoPatchelfHook,
  linux-pam,
  scdoc,
  versionCheckHook,
}:

zigPackage {
  pname = "zgsld-greetd";
  version = "0.1.0";

  src = lib.cleanSource ../.;
  nativeBuildInputs = [
    autoPatchelfHook
    scdoc
  ];
  buildInputs = [ linux-pam ];

  zigBuildFlags = [
    "--release=safe"
    "-Dman-pages=enabled"
  ];

  nativeInstallCheckInputs = [ versionCheckHook ];
  doInstallCheck = stdenv.buildPlatform.canExecute stdenv.hostPlatform;

  meta = {
    description = "A greetd-compatible daemon built on ZGSLD";
    homepage = "https://github.com/ashametrine/zgsld-greetd";
    license = lib.licenses.mit;
    mainProgram = "zgsld-greetd";
    platforms = lib.platforms.linux;
  };
}
