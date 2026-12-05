# tests/eval-tests.nix
# Pre-commit E2E eval 테스트 — NixOS 네트워크 노출 경계 + Darwin intent 검증
#
# 실행: nix eval --impure --file tests/eval-tests.nix
# --impure 필요: builtins.getFlake가 로컬 unlocked flake 참조
#
# 원리: Nix lazy evaluation으로 최종 config 속성만 선택적으로 평가.
# nixosTest(VM)과 달리 ~1-2초에 완료되어 pre-commit에 적합.
#
# 반환값: 모든 테스트 통과 시 true, 실패 시 assertion error (빌드 실패)
let
  flake = builtins.getFlake (toString ./..);
  nixpkgsLib = flake.inputs.nixpkgs.lib;
  constants = import ../libraries/constants.nix;

  # NixOS config (greenhead-minipc)
  nixosCfg = flake.nixosConfigurations.greenhead-minipc.config;
  nixosBase = flake.nixosConfigurations.greenhead-minipc;

  # Pushover 전송 helper는 service-lib 자체에 store 경로를 주입한다. 플랫폼별 소비자가
  # 별도로 PUSHOVER_LIB를 설정하지 않아도 같은 stdin-config 전송 경로를 사용해야 한다.
  serviceLibFor = pkgs: import ../modules/nixos/lib/service-lib.nix { inherit pkgs; };
  serviceLibHasPushover =
    pkgs:
    let
      serviceLib = serviceLibFor pkgs;
      pushoverLib = pkgs.writeText "pushover.sh" (
        builtins.readFile ../modules/shared/scripts/lib/pushover.sh
      );
    in
    nixpkgsLib.hasInfix (builtins.unsafeDiscardStringContext (toString pushoverLib)) serviceLib.drvAttrs.text
    && !(nixpkgsLib.hasInfix "@pushoverLib@" serviceLib.drvAttrs.text);

  # 옵션 타입이 특정 값을 거부/허용하는지 evalModules 레벨에서 확인하는 헬퍼.
  # extendModules로 실 config 위에 해당 leaf만 오버라이드해 강제 평가한다 —
  # lazy evaluation이라 다른 옵션은 재평가되지 않고, 오버라이드한 leaf의 타입 체크만 트리거된다.
  # (#1367: immichBackup/karakeepBackup.retentionDays가 int라 음수를 받아들이던 결함)
  retentionDaysEval =
    optionPath: value:
    builtins.tryEval (
      nixpkgsLib.getAttrFromPath optionPath
        (nixosBase.extendModules { modules = [ (nixpkgsLib.setAttrByPath optionPath value) ]; }).config
    );

  # Darwin intent 검증은 여기서 직접 수행한다.
  # 범위: evaluation-safe value-level 설정만 검증.
  # 제외: postActivation, symbolic hotkeys, GUI 세션/WindowServer 의존 동작.
  #   postActivation은 문자열 구조(D36: 스크롤 복구의 실행 주체와 순서)만 예외로 검증한다 (#1400).
  darwinCfgs = flake.darwinConfigurations;
  personalDarwinHosts = [
    "greenhead-MacBookPro"
  ];
  expectedDarwinHosts = personalDarwinHosts ++ [
    "work-MacBookPro"
  ];
  darwinHostNames = builtins.attrNames darwinCfgs;
  unexpectedDarwinHosts = builtins.filter (
    name: !(builtins.elem name expectedDarwinHosts)
  ) darwinHostNames;

  inherit (constants.network) minipcTailscaleIP;

  # Codex 피드백: constants.nix와 테스트가 같은 값을 공유하므로
  # minipcTailscaleIP 자체가 Tailscale CGNAT 범위(100.64.0.0/10)인지 독립 검증
  isTailscaleCGNAT =
    let
      parts = builtins.match "([0-9]+)\\.([0-9]+)\\.([0-9]+)\\.([0-9]+)" minipcTailscaleIP;
      octet1 = builtins.fromJSON (builtins.elemAt parts 0);
      octet2 = builtins.fromJSON (builtins.elemAt parts 1);
    in
    parts != null && octet1 == 100 && octet2 >= 64 && octet2 <= 127;

  # ═══════════════════════════════════════════════════════════════
  # 헬퍼 함수
  # ═══════════════════════════════════════════════════════════════

  # 모든 homeserver 서비스의 포트 수집 (port 옵션이 있는 서비스만)
  homeserverPorts =
    let
      services = nixosCfg.homeserver;
      portServices = builtins.filter (name: services.${name} ? port) (builtins.attrNames services);
    in
    map (name: {
      inherit name;
      port = services.${name}.port;
    }) portServices;

  # 포트 값만 추출
  allPorts = map (s: s.port) homeserverPorts;

  # 중복 포트 확인: 포트 수 == 고유 포트 수
  uniquePorts = builtins.length (
    builtins.attrNames (
      builtins.listToAttrs (
        map (s: {
          name = toString s.port;
          value = s.name;
        }) homeserverPorts
      )
    )
  );

  # OCI 컨테이너 설정
  containers = nixosCfg.virtualisation.oci-containers.containers;
  containerNames = builtins.attrNames containers;

  # host network allowlist — 이 목록에 없는 컨테이너가 --network=host를 사용하면 실패
  hostNetworkAllowlist = [
    "uptime-kuma"
  ];

  # 컨테이너가 --network=host를 사용하는지 확인
  # --network=host, --net=host (결합형) + --network host, --net host (공백 분리형) 모두 감지
  # Codex 피드백: 공백 분리형 [ "--network" "host" ] 도 podman이 수용하므로 감지 필요
  hasAdjacentPair =
    flag: value: list:
    let
      len = builtins.length list;
      indices = builtins.genList (i: i) (if len > 0 then len - 1 else 0);
    in
    builtins.any (i: builtins.elemAt list i == flag && builtins.elemAt list (i + 1) == value) indices;

  hasHostNetwork =
    name:
    let
      # or [] 없이 직접 접근: NixOS oci-containers 옵션이 항상 존재하므로, schema 변경 시 에러로 감지
      extraOptions = containers.${name}.extraOptions;
    in
    builtins.elem "--network=host" extraOptions
    || builtins.elem "--net=host" extraOptions
    || hasAdjacentPair "--network" "host" extraOptions
    || hasAdjacentPair "--net" "host" extraOptions;

  # 컨테이너의 ports 속성
  # or [] 없이 직접 접근: NixOS oci-containers 옵션이 항상 존재
  containerPorts = name: containers.${name}.ports;

  # Codex 피드백: extraOptions에 -p/--publish/-P로 포트를 우회 노출하는지 검사
  # 예: extraOptions = [ "--publish=0.0.0.0:8080:80" ] 또는 [ "-p" "0.0.0.0:8080:80" ]
  # Opus 피드백: -P/--publish-all도 감지 (모든 EXPOSE 포트를 호스트에 공개)
  hasPublishInExtraOptions =
    name:
    let
      extraOptions = containers.${name}.extraOptions;
    in
    builtins.any (
      opt:
      builtins.match "--publish(=.+)?" opt != null
      || builtins.match "-p(=.+)?" opt != null
      || opt == "-P"
      || opt == "--publish-all"
    ) extraOptions;

  noExtraPublish = builtins.all (name: !hasPublishInExtraOptions name) containerNames;

  # 모든 컨테이너 포트가 127.0.0.1: 접두사인지 확인
  allPortsLocalhost = builtins.all (
    name:
    let
      ports = containerPorts name;
    in
    if hasHostNetwork name then
      ports == [ ] # host network 컨테이너는 ports가 비어야 함
    else
      builtins.all (p: builtins.substring 0 10 p == "127.0.0.1:") ports
  ) containerNames;

  # host network 컨테이너가 allowlist에 포함되어 있는지
  hostNetworkContainers = builtins.filter hasHostNetwork containerNames;
  allHostNetworkAllowed = builtins.all (
    name: builtins.elem name hostNetworkAllowlist
  ) hostNetworkContainers;

  # allowlist에 있지만 실제로 host network를 사용하지 않는 항목이 없는지 (allowlist 정확성)
  allAllowlistUsed = builtins.all (
    name: builtins.elem name containerNames && hasHostNetwork name
  ) hostNetworkAllowlist;

  # host network 컨테이너의 listen address 검증
  # Opus 피드백: Nix select-or 우선순위는 == 보다 높지만, 명시적 괄호로 의도 명확화
  uptimeKumaLocalhostOnly =
    (containers.uptime-kuma.environment.UPTIME_KUMA_HOST or "") == "127.0.0.1";

  # ═══════════════════════════════════════════════════════════════
  # Caddy 검증 헬퍼
  # ═══════════════════════════════════════════════════════════════
  caddyVhosts = nixosCfg.services.caddy.virtualHosts;
  vhostNames = builtins.attrNames caddyVhosts;
  caddyEnv = nixosCfg.systemd.services.caddy-env;
  caddyService = nixosCfg.systemd.services.caddy;
  caddyTokenCiphertext = "${nixosCfg.age.secrets.cloudflare-dns-api-token.file}";

  # #1284: 기본값은 constants와 같아서 배선 결함을 드러내지 못한다.
  # 네 공개 포트를 한 번에 바꿔 proxy와 backend가 같은 옵션을 소비하는지 확인한다.
  caddyPortOverrideCfg =
    (nixosBase.extendModules {
      modules = [
        {
          homeserver = {
            immich.port = 9999;
            uptimeKuma.port = 9998;
            copyparty.port = 9997;
            karakeep.port = 9996;
          };
        }
      ];
    }).config;
  caddyPortOverrideContainers = caddyPortOverrideCfg.virtualisation.oci-containers.containers;

  # 줄 전체를 매칭해 포트 접두사 일치나 주석으로 통과하는 것을 막는다.
  caddyProxyPorts =
    cfg: service:
    let
      extraConfig =
        cfg.services.caddy.virtualHosts."${
          constants.domain.subdomains.${service}
        }.${constants.domain.base}".extraConfig;
      matches = map (builtins.match "[ \t]*reverse_proxy localhost:([0-9]+)[ \t]*") (
        nixpkgsLib.splitString "\n" extraConfig
      );
    in
    map (match: builtins.head match) (builtins.filter (match: match != null) matches);

  # Codex 피드백: builtins.all on empty list = true (vacuous truth)
  # Caddy가 활성화되어 있으면 vhosts가 비어있으면 안 됨
  hasVhosts = vhostNames != [ ];

  allVhostsTailscaleOnly = builtins.all (
    name: caddyVhosts.${name}.listenAddresses == [ minipcTailscaleIP ]
  ) vhostNames;

  caddyGlobalConfig = nixosCfg.services.caddy.globalConfig;
  # Codex 피드백: IP의 .을 리터럴로 이스케이프, 줄 시작 기준 매칭
  # NixOS caddy 모듈은 globalConfig를 프로그래밍적으로 생성하므로 주석 우회 위험은 낮지만,
  # 방어적으로 비주석 줄만 매칭
  # default_bind 검증: builtins.split 기반
  # 이유: builtins.match의 `.`는 newline을 매칭하지 않으므로 (POSIX ERE),
  # globalConfig가 3줄 이상이면 `.*`가 첫 줄까지만 매칭하여 regex가 실패.
  # builtins.split은 문자열 전체를 대상으로 검색하므로 newline 문제 없음.
  escapedIP = builtins.replaceStrings [ "." ] [ "\\." ] minipcTailscaleIP;

  # "default_bind 100\.79\.80\.95" 뒤에 공백 없이 줄이 끝나야 함
  # Opus 피드백: Caddy default_bind는 공백으로 다중 주소를 받으므로,
  # `default_bind 100.79.80.95 0.0.0.0`이면 기존 테스트를 통과하면서 0.0.0.0에도 바인딩.
  # [ \t]*\n 패턴으로 IP 뒤에 다른 주소가 없는지 검증.
  # Opus 피드백: 후행 \n 없을 시 매칭 실패 방지 — globalConfig에 "\n" 어펜드.
  hasDefaultBind =
    builtins.isString caddyGlobalConfig
    &&
      builtins.length (
        builtins.split ("default_bind[ \t]+" + escapedIP + "[ \t]*\n") (caddyGlobalConfig + "\n")
      ) > 1;

  # Codex 피드백: default_bind가 2번 이상 나타나면, Caddy는 마지막 값을 사용.
  # 두 번째 default_bind 0.0.0.0이 추가되면 첫 번째 테스트가 통과하지만 실제로는 공개 바인딩.
  # builtins.split으로 occurrences 카운트: split 결과 = [비매칭, [매칭], 비매칭, ...]
  # 매칭 횟수 = (length - 1) / 2
  defaultBindCount =
    let
      parts = builtins.split "default_bind" caddyGlobalConfig;
    in
    (builtins.length parts - 1) / 2;
  singleDefaultBind = defaultBindCount == 1;

  # Opus 피드백: services.caddy.extraConfig로 site block을 직접 추가하면
  # listenAddresses/default_bind 제약을 모두 우회하여 0.0.0.0에 바인딩 가능
  caddyExtraConfig = nixosCfg.services.caddy.extraConfig;

  # Opus 피드백: vhost extraConfig 내부의 `bind` 디렉티브는 listenAddresses를 오버라이드.
  # 예: extraConfig = "bind 0.0.0.0\nreverse_proxy ..." 이면 Test 3b를 통과하면서도 공개 노출.
  # Opus 피드백: 들여쓰기된 `  bind 0.0.0.0`도 감지해야 함.
  # 정규화: "\n" 프리펜드로 첫 줄도 "\n[ \t]*bind " 패턴에 통일.
  noBindInVhosts = builtins.all (
    name:
    let
      ec = caddyVhosts.${name}.extraConfig;
      normalized = "\n" + ec;
    in
    builtins.length (builtins.split "\n[ \t]*bind[ \t]" normalized) == 1
  ) vhostNames;

  # ═══════════════════════════════════════════════════════════════
  # Caddy virtualHost 완전성 검증
  # ═══════════════════════════════════════════════════════════════
  allSubdomainsHaveVhosts = builtins.all (
    sub: builtins.elem "${constants.domain.subdomains.${sub}}.${constants.domain.base}" vhostNames
  ) (builtins.attrNames constants.domain.subdomains);

  # ═══════════════════════════════════════════════════════════════
  # 방화벽 검증 헬퍼
  # ═══════════════════════════════════════════════════════════════
  fw = nixosCfg.networking.firewall;

  # Codex 피드백: allowedTCPPorts == [] 로 엄격화 (서비스 포트만이 아닌 전체 차단)
  # 모든 TCP 접근은 trustedInterfaces(tailscale0)를 통해서만 허용
  noTcpPortsOpen = fw.allowedTCPPorts == [ ];

  # Podman 6부터 nixpkgs는 iptables의 podman+ 패턴에 DNS를 허용한다.
  # 기본 브릿지와 자동 이름을 쓰는 Immich·Karakeep 브릿지의 컨테이너 DNS에 필요하다.
  fwInterfaces = fw.interfaces;
  fwInterfaceNames = builtins.attrNames fwInterfaces;
  allowedInterfaceDnsPorts = {
    "podman+" = [ 53 ];
  };
  allSafeInterfaceKeysExist = builtins.all (ifName: builtins.elem ifName fwInterfaceNames) (
    builtins.attrNames allowedInterfaceDnsPorts
  );
  interfacePortsMatchAllowlist = builtins.all (
    ifName:
    let
      iface = fwInterfaces.${ifName};
      allowedPorts = allowedInterfaceDnsPorts.${ifName} or [ ];
    in
    (iface.allowedTCPPorts or [ ]) == allowedPorts
    && (iface.allowedTCPPortRanges or [ ]) == [ ]
    && (iface.allowedUDPPorts or [ ]) == allowedPorts
    && (iface.allowedUDPPortRanges or [ ]) == [ ]
  ) fwInterfaceNames;

  # Codex 피드백: 수동 방화벽 규칙 인젝션 방지
  # extraInputRules, extraForwardRules가 비어야 함
  # Opus 피드백: NixOS 옵션이 항상 존재하므로 or "" 불필요 (or [] 제거와 일관)
  noRawFirewallRules = fw.extraInputRules == "" && fw.extraForwardRules == "";

  # extraCommands/extraStopCommands allowlist 검증
  # NixOS NAT 모듈이 cleanup 명령(-D/-F/-X)을 extraCommands에 자동 생성하므로 전체 매칭 불가
  # 보안 관련 규칙만 검증: nixos-fw-accept (NixOS 방화벽의 트래픽 허용 액션)
  # 현재 허용: karakeep webhook 브리지 (podman+ → webhookPort)
  # 규칙 문자열은 karakeep-notify.nix의 iptables 명령과 정확히 일치해야 함
  # 새 서비스가 extraCommands를 사용할 경우, 해당 규칙과 expectedFwAcceptCount를 업데이트
  karakeepNotifyCfg = nixosCfg.homeserver.karakeepNotify;
  karakeepNotifyActive = karakeepNotifyCfg.enable && nixosCfg.homeserver.karakeep.enable;

  # 허용된 karakeep iptables 규칙 문자열
  karakeepExtraCmd = "iptables -I nixos-fw 1 -i podman+ -p tcp --dport ${toString karakeepNotifyCfg.webhookPort} -j nixos-fw-accept";

  # extraCommands에서 nixos-fw-accept 출현 횟수 (= 트래픽 허용 규칙 수)
  # NAT cleanup 명령은 nixos-fw-accept를 사용하지 않으므로 카운트에서 자연 제외
  fwAcceptCount =
    let
      parts = builtins.split "nixos-fw-accept" fw.extraCommands;
    in
    builtins.length (builtins.filter builtins.isList parts);

  expectedFwAcceptCount = if karakeepNotifyActive then 1 else 0;

  # karakeep 규칙이 extraCommands에 정확히 포함되어야 함 (규칙 내용 변경 감지)
  # builtins.split는 regex를 사용하므로 podman+의 +를 이스케이프
  # 현재 규칙 문자열에 다른 regex 특수문자(. [ ( * ? { ^ $ |) 없음
  karakeepExtraCmdRegex = builtins.replaceStrings [ "+" ] [ "\\+" ] karakeepExtraCmd;
  karakeepRulePresent =
    if karakeepNotifyActive then
      builtins.length (builtins.split karakeepExtraCmdRegex fw.extraCommands) > 1
    else
      true;

  # extraStopCommands: NixOS 시스템 콘텐츠 없으므로 정확 매칭
  allowedExtraStopCommands =
    if karakeepNotifyActive then
      ''
        iptables -D nixos-fw -i podman+ -p tcp --dport ${toString karakeepNotifyCfg.webhookPort} -j nixos-fw-accept 2>/dev/null || true
      ''
    else
      "";

  # 비NixOS-관례 트래픽 허용 타겟 검사 (우회 방지)
  # NixOS 관례는 -j nixos-fw-accept (소문자) — 위 fwAcceptCount로 검증
  # NAT cleanup 명령은 체인명(-j nixos-nat-pre 등)을 사용하므로 false positive 없음
  noRawAcceptInExtraCommands =
    builtins.all
      (
        target:
        builtins.length (builtins.filter builtins.isList (builtins.split target fw.extraCommands)) == 0
      )
      [
        "-j ACCEPT"
        "-j DNAT"
        "-j REDIRECT"
      ];

  extraCommandsAllowed =
    fwAcceptCount == expectedFwAcceptCount
    && karakeepRulePresent
    && noRawAcceptInExtraCommands
    && fw.extraStopCommands == allowedExtraStopCommands;

  # tailscale 포트 (UDP)
  tailscalePort = nixosCfg.services.tailscale.port;

  # opnix 1Password SA token materialization
  opnixCfg = nixosCfg.services.onepassword-secrets;
  opnixGithubPat = opnixCfg.secrets.githubPat;
  opnixGithubPatPathMatch = builtins.match "/run/opnix/([^/]+)/github-pat" opnixGithubPat.path;
  opnixGithubPatExpectedOwner =
    if opnixGithubPatPathMatch == null then null else builtins.elemAt opnixGithubPatPathMatch 0;
  opnixTokenSecret = nixosCfg.age.secrets.opnix-service-account-token;
  opnixTmpfilesRules = nixosCfg.systemd.tmpfiles.rules;

  # Darwin sudo.extraConfig 정규화 헬퍼
  splitLines = text: builtins.filter builtins.isString (builtins.split "\n" text);

  isBlankLine = line: builtins.match "[[:space:]]*" line != null;
  isKnownDarwinSudoMetadataLine =
    line:
    builtins.elem line [
      "# Keep terminfo database for root and %admin."
      "Defaults:root,%admin env_keep+=TERMINFO_DIRS"
      "Defaults:root,%admin env_keep+=TERMINFO"
    ];

  expectedDarwinSudoRule = cfg: "${cfg.system.primaryUser} ALL=(ALL) NOPASSWD: ALL";

  normalizedDarwinSudoPolicyLines =
    cfg:
    builtins.filter (line: !(isBlankLine line || isKnownDarwinSudoMetadataLine line)) (
      splitLines cfg.security.sudo.extraConfig
    );

  darwinSudoRuleMatchesExactly =
    cfg:
    let
      policyLines = normalizedDarwinSudoPolicyLines cfg;
    in
    builtins.length policyLines == 1 && builtins.elemAt policyLines 0 == expectedDarwinSudoRule cfg;

  # Remote TCC 정책 자체는 host runtime state라 eval 대상이 아니다. 대신 선택한 C/D 정책이
  # 의존하는 선언 surface(앱 설치, launcher 복구, Claude internal allowlist)만 잠근다.
  claudeSettings = builtins.fromJSON (
    builtins.readFile ../modules/shared/programs/claude/files/settings.json
  );
  claudeRcFlockSelector = import ../libraries/claude-rc-flock.nix;
  # production 선택자가 읽는 surface를 그대로 재현한다 — 판정은 stdenv.hostPlatform 경유이며
  # (별칭 deprecation 경위는 tests/suites/stdenv-platform-guard.sh), 이 fake가 구 surface에
  # 남으면 선택자 평가가 attribute missing으로 즉시 실패한다. 둘은 함께 갱신해야 한다.
  fakeFlockPkgs = isLinux: {
    stdenv.hostPlatform = { inherit isLinux; };
    util-linux = "util-linux";
    flock = "discoteq-flock";
  };
  claudeRcLinuxFlock = claudeRcFlockSelector { pkgs = fakeFlockPkgs true; };
  claudeRcDarwinFlock = claudeRcFlockSelector { pkgs = fakeFlockPkgs false; };
  expectedClaudeAdditionalDirectories = [ "~/Workspace" ];

  normalizedCaskName = cask: if builtins.isAttrs cask then cask.name else cask;
  ghosttyCaskCount =
    cfg:
    builtins.length (builtins.filter (cask: normalizedCaskName cask == "ghostty") cfg.homebrew.casks);
  # Ghostty AppSupport 스텁 (#1232): macOS에서 XDG보다 나중에 로드되어 이기는 슬롯.
  # 스텁에 설정 지시어가 들어가는 순간 Nix 선언을 덮는 override 레이어가 부활한다.
  ghosttyAppSupportPath = "Library/Application Support/com.mitchellh.ghostty/config";
  # Ghostty 지시어는 전부 key = value 형태다. 주석·빈 줄만 남았는지로 불활성을 판정한다.
  ghosttyStubIsInert =
    text:
    text != ""
    && builtins.all (line: builtins.match "[[:space:]]*(#.*)?" line != null) (
      nixpkgsLib.splitString "\n" text
    );

  claudeRcAgent =
    cfg: cfg.home-manager.users.${cfg.system.primaryUser}.launchd.agents.claude-rc-ensure;
  claudeRcDeclaredInstances =
    cfg: builtins.fromJSON (claudeRcAgent cfg).config.EnvironmentVariables.CLAUDE_RC_DECLARED_INSTANCES;
  shottrActivation = cfg: cfg.home-manager.users.${cfg.system.primaryUser}.home.activation;
  shottrActivationEntryNames = [
    "checkShottrFolderAndWarn"
    "applyShottrCoreSettings"
    "applyShottrLicenseFromSecret"
  ];
  hasShottrActivationEntries =
    activation:
    builtins.all (
      name:
      builtins.hasAttr name activation
      && builtins.isAttrs activation.${name}
      && activation.${name} ? data
      && builtins.isString activation.${name}.data
    ) shottrActivationEntryNames;

  # #1400: postActivation은 root 컨텍스트로 실행되므로, activateSettings가 롤백시키는
  # 스크롤 방향을 재설정하는 defaults write에도 asUser 전환이 없으면 root의 전역
  # 환경설정에 기록되고 대상(로그인) 사용자의 값은 복구되지 않는다. symbolic hotkeys와
  # 동일한 asUser 패턴을 강제해 이 회귀를 evaluation 단계에서 잡는다.
  #
  # 사용자·값·도메인을 느슨한 hasInfix로만 검사하면 asUser에 다른 사용자(root 등)를
  # 넣거나 값을 true로 뒤집거나 도메인을 바꿔도 통과한다. modules/darwin/configuration.nix의
  # asUser는 evaluation에서 직접 참조할 수 없는 순수 let 바인딩이므로, D2
  # (darwinSudoRuleMatchesExactly)와 같은 방식으로 cfg.system.primaryUser(asUser가 확장하는
  # ${username}과 동일한 값, configuration.nix의 `system.primaryUser = username;`)로 기대
  # 줄 전체를 재구성해 정확히 일치하는지 비교한다.
  postActivationLines =
    cfg: nixpkgsLib.splitString "\n" cfg.system.activationScripts.postActivation.text;
  isCommentLine = line: builtins.match "[[:space:]]*#.*" line != null;
  trimLeadingWhitespace =
    line:
    let
      m = builtins.match "[[:space:]]*(.*)" line;
    in
    if m == null then line else builtins.head m;
  # needle을 포함하는(주석 줄 제외) 첫 줄의 인덱스. 없으면 null.
  firstCodeLineIndexContaining =
    needle: codeLines:
    let
      idxs = builtins.filter (i: i != null) (
        nixpkgsLib.imap0 (i: line: if nixpkgsLib.hasInfix needle line then i else null) codeLines
      );
    in
    if idxs == [ ] then null else builtins.elemAt idxs 0;
  expectedScrollRestoreLine =
    cfg:
    let
      user = cfg.system.primaryUser;
    in
    ''launchctl asuser "$(id -u -- ${user})" sudo --user=${user} --set-home -- defaults write -g com.apple.swipescrolldirection -bool false'';
  scrollRestoreIsAsUserAfterActivate =
    cfg:
    let
      # 셸 주석에서 스크롤 키를 언급해도 오탐하지 않도록 실행 줄만 본다.
      codeLines = builtins.filter (line: !isCommentLine line) (postActivationLines cfg);
      activateIdx = firstCodeLineIndexContaining "activateSettings -u" codeLines;
      scrollCodeLines = builtins.filter (
        line: nixpkgsLib.hasInfix "com.apple.swipescrolldirection" line
      ) codeLines;
      scrollIdx = firstCodeLineIndexContaining "com.apple.swipescrolldirection" codeLines;
    in
    activateIdx != null
    && scrollIdx != null
    && scrollIdx > activateIdx
    # 키를 언급하는 실행 줄이 정확히 1개여야 함 (중복·bare 줄 잔존 방지)
    && builtins.length scrollCodeLines == 1
    && trimLeadingWhitespace (builtins.elemAt scrollCodeLines 0) == expectedScrollRestoreLine cfg;

  # tmux 순정 계약 (#1101): 플러그인·직접 만든 키·pane 노트 스크립트 배선이 없고,
  # 호환 설정·상태줄·pane 테두리의 Git 브랜치 표시는 남는다. darwin 호스트 루프와
  # NixOS 전역 리스트가 같은 판정을 공유한다(guard가 false면 hm을 평가하지 않는다).
  # 실제 로드 본문은 HM이 만든 ~/.config/tmux/tmux.conf와, 그 마지막 줄의
  # source-file이 읽는 ~/.tmux/tmux.conf 링크 원본을 이어 붙인 것이다.
  tmuxDeployedConf =
    hm:
    hm.xdg.configFile."tmux/tmux.conf".text
    + "\n"
    + builtins.readFile hm.home.file.".tmux/tmux.conf".source;
  tmuxConfLines = hm: nixpkgsLib.splitString "\n" (tmuxDeployedConf hm);
  # 줄 맨 앞의 tmux 명령(별칭 포함)으로 거른다. 휠 바인딩처럼 인자 안에 든 명령은 세지 않는다.
  tmuxCommandLines =
    hm: commands:
    builtins.filter (line: builtins.match "[[:space:]]*(${commands})([[:space:]].*)?" line != null) (
      tmuxConfLines hm
    );
  tmuxBindLines = hm: tmuxCommandLines hm "bind|bind-key|unbind|unbind-key";
  tmuxOptionHasInfix =
    hm: option: needle:
    builtins.any (
      line: nixpkgsLib.hasPrefix "set -g ${option} " line && nixpkgsLib.hasInfix needle line
    ) (tmuxConfLines hm);
  tmuxVanillaTests = label: guard: hm: [
    {
      name = "Test TMX1 ${label}: tmux 플러그인이 비어 있고 sensible도 로드하지 않아야 함";
      cond = guard && hm.programs.tmux.plugins == [ ] && !hm.programs.tmux.sensibleOnTop;
    }
    {
      name = "Test TMX2 ${label}: home.file에 .tmux/scripts/ 스크립트 링크가 없어야 함";
      cond =
        guard && !builtins.any (nixpkgsLib.hasInfix ".tmux/scripts/") (builtins.attrNames hm.home.file);
    }
    {
      name = "Test TMX3 ${label}: home.packages에 yq-go가 없어야 함";
      cond = guard && !builtins.any (p: (p.pname or p.name or "") == "yq-go") hm.home.packages;
    }
    {
      # 노트와 세션 저장 파일이 든 상위 폴더(~/.tmux, ~/.local/share/tmux)까지 본다.
      # 상위 폴더를 통째로 지우거나 옮기는 activation도 같은 데이터를 건드린다.
      name = "Test TMX4 ${label}: createTmuxDirs가 없고 어떤 activation도 노트·resurrect 경로와 그 상위 폴더를 다루지 않아야 함";
      cond =
        guard
        && !(hm.home.activation ? createTmuxDirs)
        && !builtins.any (
          entry:
          let
            data = entry.data or "";
          in
          builtins.any (needle: nixpkgsLib.hasInfix needle data) [
            "pane-notes"
            "tmux/resurrect"
            ".tmux"
            "share/tmux"
          ]
        ) (builtins.attrValues hm.home.activation);
    }
    {
      name = "Test TMX5 ${label}: age.secrets에 pane-note-links가 없어야 함";
      cond =
        guard
        && !(hm.age.secrets ? "pane-note-links")
        && !builtins.any (secret: nixpkgsLib.hasInfix "pane-note" secret.path) (
          builtins.attrValues hm.age.secrets
        );
    }
    {
      # bind 줄로 드러나지 않는 로드 경로도 막는다: 최상위 run-shell·if-shell은 외부 스크립트나
      # 조건부 bind를 실행하고, 추가 source-file은 이 본문 밖의 설정을 읽는다.
      name = "Test TMX6 ${label}: tmux 바인딩은 마우스 휠 두 줄뿐이고 run-shell·if-shell·추가 source-file과 칸 제목·노트·스크립트 참조가 없어야 함";
      cond =
        guard
        && (
          let
            binds = tmuxBindLines hm;
            conf = tmuxDeployedConf hm;
          in
          builtins.length binds == 2
          && builtins.any (nixpkgsLib.hasInfix "-n WheelUpPane ") binds
          && builtins.any (nixpkgsLib.hasInfix "-n WheelDownPane ") binds
          && tmuxCommandLines hm "run-shell|run|if-shell|if" == [ ]
          && tmuxCommandLines hm "source-file|source" == [ "source-file ~/.tmux/tmux.conf" ]
          && !nixpkgsLib.hasInfix "@custom_pane_title" conf
          && !nixpkgsLib.hasInfix "@pane_note_path" conf
          && !nixpkgsLib.hasInfix ".tmux/scripts" conf
        );
    }
    {
      # 제거 과정에서 유지 대상이 함께 사라지는 회귀를 잡는 잠금. source-file 연결과
      # mouse는 아래 설정·휠 바인딩이 실제로 로드되기 위한 전제다.
      name = "Test TMX7 ${label}: 호환 설정과 상태줄·테두리의 Git 브랜치 표시가 유지되어야 함";
      cond =
        guard
        && (
          let
            lines = tmuxConfLines hm;
          in
          nixpkgsLib.hasInfix "source-file ~/.tmux/tmux.conf" hm.xdg.configFile."tmux/tmux.conf".text
          && hm.programs.tmux.mouse
          && builtins.elem "set -g extended-keys-format csi-u" lines
          && builtins.elem ''set -ga terminal-overrides ",xterm-256color:Tc"'' lines
          && builtins.elem ''set -ga terminal-overrides ",xterm-ghostty:Tc"'' lines
          && builtins.elem ''set -ga terminal-overrides ",tmux-256color:Tc"'' lines
          && builtins.elem "set -g allow-passthrough on" lines
          && builtins.elem "set -g set-clipboard on" lines
          && tmuxOptionHasInfix hm "pane-border-format" "git symbolic-ref"
          && tmuxOptionHasInfix hm "status-right" "git symbolic-ref"
        );
    }
  ];

  # wt는 배포에서만 제거한다. 기존 worktree·trust·활성 세션은 자동 정리하지 않는다.
  wtRetirementTests = label: guard: hm: [
    {
      name = "Test WT1 ${label}: 커스텀 wt 실행 파일과 helper가 배포되지 않아야 함";
      cond =
        guard
        && !builtins.any
          (
            path:
            builtins.any (prefix: path == prefix || nixpkgsLib.hasPrefix "${prefix}/" path) [
              ".local/bin/wt"
              ".local/bin/.wt-real"
              ".local/lib/wt"
            ]
          )
          (
            # 키와 실제 배포 위치(target)를 모두 본다 — 다른 키로 같은 경로를 배포해도 잡는다.
            builtins.attrNames hm.home.file ++ map (file: file.target) (builtins.attrValues hm.home.file)
          );
    }
    {
      name = "Test WT2 ${label}: Home Manager activation이 기존 worktree·trust·세션을 자동 정리하지 않아야 함";
      cond =
        guard
        && !builtins.any (
          entry:
          builtins.any (needle: nixpkgsLib.hasInfix needle (entry.data or "")) [
            "wt cleanup"
            "git worktree remove"
            "git worktree prune"
            "gc-worktree-projects"
            "untrust-project"
            "kill-session"
            "kill-server"
          ]
        ) (builtins.attrValues hm.home.activation);
    }
  ];

  # Neovim 설정의 정본은 ~/.config/nvim 심볼릭 링크(files/nvim)다. HM이 그 아래 파일을 만들면 링크와
  # 충돌하므로 plugins·extraConfig는 비우고, initLua에는 HM이 provider를 끄려고 스스로 넣는 문장만
  # 남아야 한다. HM이 이 문장 형식을 바꾸면 여기서 먼저 깨져 재검토를 강제한다.
  neovimInitLuaIsProviderOnly =
    text:
    builtins.all (
      stmt: builtins.match "[[:space:]]*(vim\\.g\\.loaded_[a-z0-9]+_provider=0)?[[:space:]]*" stmt != null
    ) (builtins.filter builtins.isString (builtins.split "[;\n]" text));
  neovimPackageNames = hm: map nixpkgsLib.getName hm.programs.neovim.extraPackages;
  isCCompilerPackageName = name: builtins.match "(gcc|clang|llvm).*" name != null;
  neovimContractTests = label: guard: hm: isLinux: [
    {
      name = "Test NV1 ${label}: programs.neovim의 plugins·extraConfig가 비고 initLua는 HM provider 비활성 문장뿐이어야 함 (files/nvim 심볼릭 링크와 충돌 방지)";
      cond =
        guard
        && hm.programs.neovim.plugins == [ ]
        && hm.programs.neovim.extraConfig == ""
        && neovimInitLuaIsProviderOnly hm.programs.neovim.initLua;
    }
    {
      # Linux 쪽 gcc 존재도 함께 요구해 C 컴파일러 판정이 실제 패키지 이름에 매치함을 보장한다.
      name = "Test NV2 ${label}: neovim extraPackages의 C 컴파일러는 Linux에만 있고(macOS는 LLVM 소스 빌드 유발) marksman 대신 markdown-oxide를 써야 함";
      cond =
        guard
        && (
          let
            names = neovimPackageNames hm;
            hasCCompiler = builtins.any isCCompilerPackageName names;
          in
          (if isLinux then hasCCompiler else !hasCCompiler)
          && !builtins.elem "marksman" names
          && builtins.elem "markdown-oxide" names
        );
    }
  ];

  # delta 기본 섹션([delta])의 값은 feature·DELTA_FEATURES·CLI로 끌 수 없다. side-by-side·navigate를
  # interactive feature에 두어야 lazygit과 비대화형 셸이 DELTA_FEATURES를 비워 끌 수 있다.
  # `DELTA_FEATURES=+`는 feature를 리셋하지 못하므로 빈 값 뒤 공백까지 확인한다.
  deltaContractTests = label: guard: hm: [
    {
      name = "Test GD1 ${label}: delta 기본 섹션에 side-by-side·navigate가 없고 features=interactive로 위임하며, git 통합이 켜지고 lazygit은 DELTA_FEATURES를 비워 호출해야 함";
      cond =
        guard
        && hm.programs.delta.enableGitIntegration
        && (
          let
            base = hm.programs.git.iniContent.delta;
            interactive = hm.programs.git.iniContent."delta \"interactive\"";
            deltaRenderers = builtins.filter (
              renderer: nixpkgsLib.hasInfix "delta" renderer.command
            ) hm.programs.lazygit.settings.git.diffRenderers;
          in
          base.features == "interactive"
          && !(base ? "side-by-side")
          && !(base ? navigate)
          && interactive."side-by-side" == true
          && interactive.navigate == true
          && deltaRenderers != [ ]
          && builtins.all (
            renderer: nixpkgsLib.hasInfix "DELTA_FEATURES= delta" renderer.command
          ) deltaRenderers
        );
    }
  ];

  # macOS sshd 보안 drop-in의 비주석 지시어 줄. sshd는 같은 키의 첫 줄만 쓰므로 키별로 한 줄을 요구한다.
  darwinSshdDirectiveLines =
    cfg: key:
    builtins.filter (line: builtins.match "[[:space:]]*${key}([[:space:]].*)?" line != null) (
      splitLines cfg.environment.etc."ssh/sshd_config.d/200-security.conf".text
    );

  darwinIntentTests = builtins.concatLists (
    map (
      hostName:
      let
        hasHost = builtins.hasAttr hostName darwinCfgs;
        cfg = if hasHost then darwinCfgs.${hostName}.config else null;
        hm = if hasHost then cfg.home-manager.users.${cfg.system.primaryUser} else null;
        # personal 호스트 판정: minipc matchBlock은 hostType==personal에서만 정의되므로(ssh 모듈),
        # 이 존재 여부가 hostType의 견고한 프록시다. ssh() wrapper(shell 모듈) 삭제와 독립이라,
        # wrapper가 사라져도 personal 판정이 유지돼 D19/D20 마커 검증이 회귀를 잡는다.
        isPersonalHost = hasHost && (hm.programs.ssh.settings ? "minipc");
      in
      [
        {
          name = "Test D0 ${hostName}: darwinConfigurations에 expected host가 존재해야 함";
          cond = hasHost;
        }
        {
          name = "Test D1 ${hostName}: Touch ID sudo가 활성화되어야 함";
          cond = hasHost && cfg.security.pam.services.sudo_local.touchIdAuth == true;
        }
        {
          name = "Test D2 ${hostName}: sudo.extraConfig 정규화 후 전면 NOPASSWD 규칙 1줄만 남아야 함";
          cond = hasHost && darwinSudoRuleMatchesExactly cfg;
        }
        {
          name = "Test D3 ${hostName}: Dock autohide가 true여야 함";
          cond = hasHost && cfg.system.defaults.dock.autohide == true;
        }
        {
          name = "Test D4 ${hostName}: Dock show-recents가 false여야 함";
          cond = hasHost && cfg.system.defaults.dock."show-recents" == false;
        }
        {
          name = "Test D5 ${hostName}: Dock tilesize가 constants.macos.dock.tileSize와 일치해야 함";
          cond = hasHost && cfg.system.defaults.dock.tilesize == constants.macos.dock.tileSize;
        }
        {
          name = "Test D6 ${hostName}: InitialKeyRepeat가 constants.macos.keyboard.initialKeyRepeat와 일치해야 함";
          cond =
            hasHost
            && cfg.system.defaults.NSGlobalDomain.InitialKeyRepeat == constants.macos.keyboard.initialKeyRepeat;
        }
        {
          name = "Test D7 ${hostName}: KeyRepeat가 constants.macos.keyboard.keyRepeat와 일치해야 함";
          cond =
            hasHost && cfg.system.defaults.NSGlobalDomain.KeyRepeat == constants.macos.keyboard.keyRepeat;
        }
        {
          name = "Test D8 ${hostName}: 자연 스크롤이 비활성화되어야 함";
          cond = hasHost && cfg.system.defaults.NSGlobalDomain."com.apple.swipescrolldirection" == false;
        }
        # 셸 startup 최적화 회귀 lock — modules/darwin/configuration.nix.
        # 타이밍이 아닌 config-level 불변식만 검증(결정론적, 부하 무관).
        # D-넘버는 per-host 루프와 글로벌 리스트가 공유하는 단일 시퀀스다. 글로벌 불변식(D9
        # unexpected-host)은 메인 tests 리스트에 있으므로, per-host 루프는 D8 다음 D10부터 이어진다.
        {
          name = "Test D10 ${hostName}: 시스템 compinit 중복 제거 — enableGlobalCompInit이 false여야 함";
          cond = hasHost && cfg.programs.zsh.enableGlobalCompInit == false;
        }
        {
          name = "Test D11 ${hostName}: 사문 promptinit 제거 — promptInit이 빈 문자열이어야 함 (Starship이 프롬프트를 덮어씀)";
          cond = hasHost && cfg.programs.zsh.promptInit == "";
        }
        {
          # D10이 시스템 compinit을 제거하므로 사용자 compinit이 유일 정본이 되어야 한다.
          # 부정 불변식(D10)과 긍정 불변식(이 테스트)을 한 쌍으로 잠가 단일-정본 추상화를 보호한다.
          # 검증 대상 enableCompletion/completionInit은 이 repo가 명시 설정하지 않고 home-manager
          # 업스트림 기본값(enableCompletion=true, completionInit="autoload -U compinit && compinit")에
          # 의존한다 — repo를 grep해도 설정이 안 나오는 이유다. enableGlobalCompInit=false로 시스템
          # compinit을 제거했기에 이 기본값이 유일 compinit이 되며, 깨지면(enableCompletion=false /
          # oh-my-zsh·prezto 도입 / 업스트림 변경) darwin 전 셸 completion이 전면 사망한다 → 그 회귀를
          # 조기 감지하려고 framework 기본값을 의도적으로 잠근다.
          name = "Test D12 ${hostName}: 시스템 compinit 제거의 짝 — 사용자(home-manager) compinit이 단일 정본으로 존재해야 함";
          cond =
            hasHost
            && (
              let
                hmZsh = cfg.home-manager.users.${cfg.system.primaryUser}.programs.zsh;
              in
              # enableCompletion이 켜져 있고 completionInit에 compinit 호출이 있는지 함께 검증한다.
              # builtins.match는 전체-문자열 앵커(부분 매치 아님)라 .* 래핑이 필요하고, POSIX ERE의 `.`은
              # newline을 매치하지 않아 completionInit이 멀티라인이면 전체 매치가 실패하므로 newline을
              # 공백으로 평탄화한다(현 HM 기본값은 단일 라인이라 평탄화는 방어적 no-op).
              hmZsh.enableCompletion
              &&
                builtins.match ".*compinit.*" (builtins.replaceStrings [ "\n" ] [ " " ] hmZsh.completionInit)
                != null
            );
        }
        {
          name = "Test D13 ${hostName}: Computer Use 금지 대상 허용이 활성화되어야 함";
          cond =
            hasHost
            &&
              cfg.system.defaults.CustomUserPreferences.NSGlobalDomain.ComputerUseAllowForbiddenTargets == true;
        }
        {
          # op_get 무인 SA 폴백(#1041/#1094 인접 DX) 회귀 핀 — 구현 형태가 아니라 계약 마커를 잠근다:
          # (1) SA token 경로 상수(constants.onePassword.saTokenMacRelPath)가 initContent에 배선됨
          #     (무인 경로 존재 — 경로는 상수와 동일 소스이므로 경로 정책 변경에도 테스트가 따라간다).
          # (2) biometric opt-in 플래그(OP_GET_BIOMETRIC)가 존재 — 이 마커가 사라지면 무인 컨텍스트
          #     biometric 차단 가드가 통째로 제거된 것이므로 원격/LLM 셸의 승인 대기 hang 회귀다.
          name = "Test D18 ${hostName}: op_get 무인 SA 폴백 배선 + biometric opt-in 가드 마커가 initContent에 있어야 함";
          cond =
            hasHost
            && (
              let
                zshInit = hm.programs.zsh.initContent;
              in
              nixpkgsLib.hasInfix constants.onePassword.saTokenMacRelPath zshInit
              && nixpkgsLib.hasInfix "OP_GET_BIOMETRIC" zshInit
            );
        }
        {
          # launcher/snapshot/background-scoped D 계약(#1094): stable private PATH는
          # personal Darwin의 marked child, Claude tool 셸, background session에만
          # 배선한다. vendor snapshot은 zsh 평가 PATH가 아니라 claude process.env.PATH를
          # 리터럴 기록하므로(2026-08-24 실측) rc 캡처에 의존하지 않고, snapshot 계층은
          # 멱등 append 수리를 activation(nrs 시점) + launchd WatchPaths agent(상시)
          # 두 곳에 배선해야 `timeout ssh`가 raw SSH로 새지 않는다.
          # 전역 sessionPath에는 넣지 않아 interactive Ghostty/일반 SSH를 보존한다.
          name = "Test D19 ${hostName}: headless SSH dispatcher는 personal agent child에만 배선되어야 함";
          cond =
            hasHost
            && (
              let
                stableRoot = "${hm.home.homeDirectory}/${constants.paths.headlessSshDispatcherRelPath}";
                stableBin = "${stableRoot}/bin";
                zshEnv = hm.programs.zsh.envExtra;
                zshInit = hm.programs.zsh.initContent;
                snapshotRefresh = hm.home.activation.refreshClaudeShellSnapshotPaths.data or "";
                agentEnv = (claudeRcAgent cfg).config.EnvironmentVariables;
                hasDispatcher = builtins.hasAttr constants.paths.headlessSshDispatcherRelPath hm.home.file;
                snapshotDir = "${hm.home.homeDirectory}/.claude/shell-snapshots";
                repairAgent = hm.launchd.agents.claude-snapshot-path-repair or null;
                repairAgentArgs = if repairAgent == null then [ ] else repairAgent.config.ProgramArguments or [ ];
              in
              if isPersonalHost then
                hasDispatcher
                && nixpkgsLib.hasInfix "NIXOS_CONFIG_HEADLESS_SSH" zshEnv
                && nixpkgsLib.hasInfix "CLAUDECODE" zshEnv
                && nixpkgsLib.hasInfix "CLAUDE_CODE_SESSION_KIND" zshEnv
                && nixpkgsLib.hasInfix "= \"bg\"" zshEnv
                && nixpkgsLib.hasInfix stableBin zshEnv
                && nixpkgsLib.hasInfix "BEGIN nixos-config headless SSH snapshot PATH finalizer" zshInit
                && nixpkgsLib.hasInfix stableBin zshInit
                && nixpkgsLib.hasInfix "refresh-claude-snapshot-paths.sh" snapshotRefresh
                && nixpkgsLib.hasInfix stableBin snapshotRefresh
                && !(builtins.elem stableBin hm.home.sessionPath)
                && (agentEnv.NIXOS_CONFIG_HEADLESS_SSH or "") == "1"
                && nixpkgsLib.hasPrefix "${stableBin}:" agentEnv.PATH
                && (repairAgent != null)
                && (repairAgent.enable or false)
                && nixpkgsLib.any (nixpkgsLib.hasInfix "refresh-claude-snapshot-paths.sh") repairAgentArgs
                && builtins.elem snapshotDir repairAgentArgs
                && builtins.elem stableBin repairAgentArgs
                && builtins.elem snapshotDir (repairAgent.config.WatchPaths or [ ])
                && (repairAgent.config.RunAtLoad or false)
              else
                !hasDispatcher
                && !nixpkgsLib.hasInfix stableBin zshEnv
                && !nixpkgsLib.hasInfix stableBin zshInit
                && !nixpkgsLib.hasInfix "CLAUDECODE" zshEnv
                && !nixpkgsLib.hasInfix "CLAUDE_CODE_SESSION_KIND" zshEnv
                && snapshotRefresh == ""
                && (agentEnv.NIXOS_CONFIG_HEADLESS_SSH or "") == ""
                && !nixpkgsLib.hasInfix stableBin agentEnv.PATH
                && (repairAgent == null)
            );
        }
        {
          # C + D 계약: headless alias는 1Password agent를 사용하지 않고, Codex
          # child marker와 personal dispatcher가 함께 존재한다. 기존의 전체 remote
          # command timeout 구현은 다시 들어오면 안 된다(장시간 명령 DX 보존).
          name = "Test D20 ${hostName}: C key alias와 Claude/Codex auth-phase dispatcher 계약";
          cond =
            hasHost
            && (
              let
                zshInit = hm.programs.zsh.initContent;
                stableBin = "${hm.home.homeDirectory}/${constants.paths.headlessSshDispatcherRelPath}/bin";
                sshSettings = hm.programs.ssh.settings;
                codexDarwinConfig = builtins.readFile ../modules/shared/programs/codex/files/config.darwin.toml;
              in
              if isPersonalHost then
                (sshSettings ? "minipc-headless")
                && ((sshSettings."minipc-headless".data.IdentityAgent or "") == "none")
                && (
                  (sshSettings."minipc-headless".data.IdentityFile or "")
                  == "${hm.home.homeDirectory}/${constants.onePassword.headlessKeyRelPath}"
                )
                && nixpkgsLib.hasInfix "NIXOS_CONFIG_HEADLESS_SSH = \"1\"" codexDarwinConfig
                && nixpkgsLib.hasInfix "${stableBin}/ssh" zshInit
                && nixpkgsLib.hasInfix "SSH_CONNECTION" zshInit
                && nixpkgsLib.hasInfix "CLAUDE_CODE_SESSION_KIND" zshInit
                && !nixpkgsLib.hasInfix "timeout \"$_ssh_deadline\" ssh" zshInit
                && !nixpkgsLib.hasInfix "timeout \"$_hdl_deadline\" ssh" zshInit
              else
                true
            );
        }
        {
          # Termius mobile-ssh는 개인 Mac 원격 접속용 신원이다. work Mac까지
          # 허용하면 공유 모바일 키의 blast radius가 업무 호스트로 확장되므로,
          # personal에는 정확히 1개·work에는 0개인 양방향 계약을 최종 평가값에서 검증한다.
          name = "Test D23 ${hostName}: mobile-ssh authorized key는 personal Mac에만 정확히 1개 있어야 함";
          cond =
            hasHost
            && (
              let
                authorizedKeys = cfg.users.users.${cfg.system.primaryUser}.openssh.authorizedKeys.keys;
                mobileKeyCount = builtins.length (
                  builtins.filter (key: key == constants.sshDeviceKeys.mobile) authorizedKeys
                );
              in
              if builtins.elem hostName personalDarwinHosts then mobileKeyCount == 1 else mobileKeyCount == 0
            );
        }
        {
          name = "Test D23b ${hostName}: Ghostty.app cask가 정확히 한 번 선언되어야 함";
          cond = hasHost && ghosttyCaskCount cfg == 1;
        }
        {
          name = "Test D23c ${hostName}: Ghostty AppSupport config를 Nix가 점유하고 설정 지시어가 0줄이어야 함";
          cond =
            hasHost
            && builtins.hasAttr ghosttyAppSupportPath hm.home.file
            && ghosttyStubIsInert (hm.home.file.${ghosttyAppSupportPath}.text or "");
        }
        {
          name = "Test D23d ${hostName}: shift+enter keybind의 백슬래시가 리터럴로 보존되어야 함";
          cond =
            hasHost
            && nixpkgsLib.hasInfix ''keybind = shift+enter=text:\n'' (
              hm.xdg.configFile."ghostty/config".text or ""
            );
        }
        {
          name = "Test D24 ${hostName}: Claude Remote Control ensure가 login 및 1분 주기로 자동 복구되어야 함";
          cond =
            hasHost
            && (
              let
                agent = claudeRcAgent cfg;
              in
              agent.enable
              && agent.config.RunAtLoad
              && agent.config.StartInterval == 60
              && !agent.config.AbandonProcessGroup
              && agent.config.EnvironmentVariables.CLAUDE_RC_DRIFT_POLICY == "defer"
            );
        }
        {
          name = "Test D25 ${hostName}: Claude Remote Control launchd argv가 maint ensure만 실행해야 함";
          cond =
            hasHost
            && (
              let
                args = (claudeRcAgent cfg).config.ProgramArguments;
              in
              builtins.length args == 2
              && builtins.match ".*/claude-rc-maint" (builtins.elemAt args 0) != null
              && builtins.elemAt args 1 == "ensure"
            );
        }
        {
          name = "Test D25b ${hostName}: Claude RC maint 수동 경로가 personal에서 headless launcher를 사용해야 함";
          cond =
            hasHost
            && (
              let
                source = toString hm.home.file.".local/bin/claude-rc-maint".source;
                isPersonal = builtins.elem hostName personalDarwinHosts;
              in
              builtins.match ".*/claude-rc-maint" source != null
              && (
                if isPersonal then
                  nixpkgsLib.hasInfix "claude-rc-maint-headless-launcher" source
                else
                  !nixpkgsLib.hasInfix "claude-rc-maint-headless-launcher" source
              )
            );
        }
        {
          name = "Test D26 ${hostName}: 선언 Claude Remote Control instance가 worktree+bypassPermissions 단일 entry여야 함";
          cond =
            hasHost
            && (
              let
                instances = claudeRcDeclaredInstances cfg;
                instance = if builtins.length instances == 1 then builtins.elemAt instances 0 else null;
              in
              instance != null
              &&
                builtins.attrNames instance == [
                  "capacity"
                  "path"
                  "permissionMode"
                  "spawn"
                ]
              && instance.spawn == "worktree"
              && instance.permissionMode == "bypassPermissions"
              && instance.capacity == null
              && instance.path == "${hm.home.homeDirectory}/Workspace/nixos-config"
            );
        }
        {
          name = "Test D27 ${hostName}: Shottr의 선언된 activation entries가 모두 존재해야 함";
          cond = hasHost && hasShottrActivationEntries (shottrActivation cfg);
        }
        {
          name = "Test D33 ${hostName}: 한국어 입력기 삭제 방식이 글자 단위(DeleteBy=2)로 선언되어야 함";
          cond =
            hasHost && cfg.system.defaults.CustomUserPreferences."com.apple.inputmethod.Korean".DeleteBy == 2;
        }
        {
          # agenix 영속 배치 계약 (2026-08-24 dirhelper 소실 재발 방지): darwin HM
          # 시크릿은 $TMPDIR(dirhelper 3일 미접근 청소 대상)가 아닌 영속 위치
          # (constants.paths.agenixDarwinSecretsRelPath)에 복호화되고, stale cleanup도
          # 같은 값(secretsMountPoint 단일 소스)을 봐야 한다.
          # darwin per-host 리스트의 번호는 NixOS 전역 리스트와 네임스페이스가 분리다
          # (D20이 양쪽에 독립 존재). 이 리스트의 기존 최댓값 D33(한국어 입력기) 다음.
          name = "Test D34 ${hostName}: agenix secretsDir는 dirhelper 청소권 밖 영속 경로여야 함";
          cond =
            hasHost
            && (
              let
                persistentRoot = "${hm.home.homeDirectory}/${constants.paths.agenixDarwinSecretsRelPath}";
                cleanupData = hm.home.activation.cleanupAgenixStaleGenerations.data or "";
              in
              hm.age.secretsDir == persistentRoot
              && hm.age.secretsMountPoint == "${persistentRoot}.d"
              && nixpkgsLib.hasInfix "${persistentRoot}.d" cleanupData
              && !nixpkgsLib.hasInfix "DARWIN_USER_TEMP_DIR" cleanupData
            );
        }
        {
          # MagicDNS 이름 우회 방지 (2026-09 관측): 에이전트가 `ssh greenhead-minipc`로
          # 접속하자 ssh config에 해당 Host가 없어 `Host *`의 1Password agent로 샜고,
          # dispatcher도 목적지를 글자 그대로 거르므로 raw ssh로 넘겨 승인 대기로 실패했다.
          # MiniPC로 가며 1Password agent를 쓰는 블록의 Host 패턴은 전부 dispatcher 관리
          # 대상이어야 하고, MagicDNS 짧은 이름·FQDN은 그런 블록에 반드시 묶여 있어야 한다.
          name = "Test D35 ${hostName}: MiniPC 1Password SSH Host 패턴은 MagicDNS 이름을 포함하고 모두 headless dispatcher 관리 대상이어야 함";
          cond =
            hasHost
            && (
              let
                sshSettings = hm.programs.ssh.settings;
                agentMinipcPatterns = nixpkgsLib.concatMap (
                  block:
                  if
                    (block.data.HostName or "") == constants.network.minipcTailscaleIP
                    && (block.data.IdentityAgent or "") != "none"
                  then
                    builtins.tail (nixpkgsLib.splitString " " block.data.header)
                  else
                    [ ]
                ) (builtins.attrValues sshSettings);
                dispatcherFile = hm.home.file.${constants.paths.headlessSshDispatcherRelPath} or null;
                managed = if dispatcherFile == null then [ ] else dispatcherFile.source.managedDestinations;
              in
              if isPersonalHost then
                builtins.elem constants.network.minipcTailnetHostName agentMinipcPatterns
                && builtins.elem constants.network.minipcTailnetFqdn agentMinipcPatterns
                && builtins.all (pattern: builtins.elem pattern managed) agentMinipcPatterns
              else
                true
            );
        }
        {
          name = "Test D36 ${hostName}: postActivation에 스크롤 키를 언급하는 실행 줄(주석 제외)이 정확히 1개이며, activateSettings 뒤에서 cfg.system.primaryUser로 asUser 전환된 정확한 defaults write와 일치해야 함";
          cond = hasHost && scrollRestoreIsAsUserAfterActivate cfg;
        }
        {
          # launchd는 로그인 셸 PATH를 물려받지 않는다 (#1402). 도구를 쓰는 폴더 감시 작업의
          # PATH는 home.packages로 선언한 그 도구의 bin과 macOS 시스템 경로로만 이뤄져야 한다.
          # Homebrew 경로는 우연한 외부 설치로 선언을 가리고, 다른 패키지 bin(예: GNU coreutils)은
          # 스크립트가 PATH로 찾는 find·basename 등을 BSD 도구에서 바꿔 놓는다.
          name = "Test D37 ${hostName}: Folder Actions의 rar·ffmpeg 작업 launchd PATH가 선언된 Nix 도구 bin과 /usr/bin:/bin으로만 구성되어야 함";
          cond =
            hasHost
            && (
              let
                # 같은 derivation이 여러 모듈에서 중복 선언돼도 bin 경로는 하나로 센다.
                declaredBins =
                  pname:
                  nixpkgsLib.unique (
                    map (pkg: "${nixpkgsLib.getBin pkg}/bin") (
                      builtins.filter (pkg: (pkg.pname or "") == pname) hm.home.packages
                    )
                  );
                pathEntries =
                  agent: nixpkgsLib.splitString ":" hm.launchd.agents.${agent}.config.EnvironmentVariables.PATH;
                systemPath = [
                  "/usr/bin"
                  "/bin"
                ];
                wiredTo =
                  agent: pname:
                  let
                    bins = declaredBins pname;
                  in
                  builtins.length bins == 1 && pathEntries agent == bins ++ systemPath;
              in
              wiredTo "folder-action-compress-rar" "rar"
              && wiredTo "folder-action-compress-video" "ffmpeg"
              && wiredTo "folder-action-convert-video-to-gif" "ffmpeg"
            );
        }
        {
          name = "Test D38 ${hostName}: personal Immich upload 작업은 Nix bun·mise만 PATH에 선언하고 background 자동 설치를 꺼야 함 (work 호스트는 작업 없음)";
          cond =
            hasHost
            && (
              let
                agent = hm.launchd.agents.folder-action-upload-immich or null;
                hostPkgs = darwinCfgs.${hostName}.pkgs;
              in
              if isPersonalHost then
                agent != null
                && agent.enable
                &&
                  agent.config.EnvironmentVariables.PATH == "${
                    nixpkgsLib.makeBinPath [
                      hostPkgs.bun
                      hostPkgs.mise
                    ]
                  }:/usr/bin:/bin"
                && agent.config.EnvironmentVariables.MISE_EXEC_AUTO_INSTALL == "false"
              else
                agent == null && !(hm.home.file ? ".local/bin/upload-immich.sh")
            );
        }
        {
          name = "Test D39 ${hostName}: 1Password 단축키는 두 Mac에서 activation/수동 helper로 관리하고 settings.json을 점유하지 않아야 함";
          cond =
            hasHost
            && hm.home.activation ? applyOnePasswordShortcuts
            && builtins.elem "writeBoundary" hm.home.activation.applyOnePasswordShortcuts.after
            && builtins.any (pkg: nixpkgsLib.getName pkg == "onepassword-shortcuts") hm.home.packages
            && !(hm.home.file ? ${constants.onePassword.settingsMacRelPath});
        }
        {
          name = "Test D40 ${hostName}: macOS sshd는 비밀번호 인증과 root 로그인을 각각 한 줄의 no로 꺼야 함 (공개키만 허용)";
          cond =
            hasHost
            && darwinSshdDirectiveLines cfg "PasswordAuthentication" == [ "PasswordAuthentication no" ]
            && darwinSshdDirectiveLines cfg "PermitRootLogin" == [ "PermitRootLogin no" ];
        }
        {
          name = "Test D41 ${hostName}: CustomUserPreferences에 com.apple.symbolichotkeys가 없어야 함 (dict 전체 교체로 기존 단축키 삭제 — postActivation -dict-add로만 관리)";
          cond = hasHost && !(cfg.system.defaults.CustomUserPreferences ? "com.apple.symbolichotkeys");
        }
        {
          # launchd 모듈이 채우는 null 필드는 plist에서 생략되므로 걸러서 비교한다.
          name = "Test D42 ${hostName}: agenix launchd agent의 KeepAlive는 SuccessfulExit=false 하나만 남아야 함 (upstream Crashed=false는 정상 종료마다 재스폰)";
          cond =
            hasHost
            && hm.launchd.agents.activate-agenix.enable
            &&
              nixpkgsLib.filterAttrs (_: value: value != null) hm.launchd.agents.activate-agenix.config.KeepAlive
              == {
                SuccessfulExit = false;
              };
        }
        {
          # ControlMaster no만으로는 기존 master 소켓 재사용을 막지 못하므로 ControlPath none도 본다.
          name = "Test D43 ${hostName}: minipc-codex Match 블록은 무인 표식으로만 선택되고 CODEX_CI에 의존하지 않으며, agent·대화형 master 없이 BatchMode로 접속해야 함";
          cond =
            hasHost
            && (
              let
                sshSettings = hm.programs.ssh.settings;
                # 키가 빠지면 "" 기본값이 기대값과 달라 이름 있는 실패로 끝난다.
                option = key: sshSettings."minipc-codex".data.${key} or "";
                header = option "header";
              in
              if isPersonalHost then
                (sshSettings ? "minipc-codex")
                && nixpkgsLib.hasPrefix "Match " header
                && nixpkgsLib.hasInfix "NIXOS_CONFIG_HEADLESS_SSH" header
                && nixpkgsLib.hasInfix "CODEX_PROGRAMMATIC" header
                && !nixpkgsLib.hasInfix "CODEX_CI" header
                && option "IdentityAgent" == "none"
                && option "BatchMode" == "yes"
                && option "ControlMaster" == "no"
                && option "ControlPath" == "none"
              else
                true
            );
        }
        {
          # enableUpdateCheck·enableExtensionUpdateCheck도 HM이 settings.json을 생성하게 만든다.
          name = "Test D44 ${hostName}: VSCode는 확장 디렉터리를 불변으로 두고 HM userSettings·keybindings·update check 옵션을 쓰지 않아야 함 (settings/keybindings는 mkOutOfStoreSymlink 정본)";
          cond =
            hasHost
            && (
              let
                vscode = hm.programs.vscode;
                profile = vscode.profiles.default;
              in
              vscode.enable
              && vscode.mutableExtensionsDir == false
              && profile.userSettings == { }
              && profile.keybindings == [ ]
              && profile.enableUpdateCheck == null
              && profile.enableExtensionUpdateCheck == null
            );
        }
      ]
      ++ tmuxVanillaTests hostName hasHost hm
      ++ wtRetirementTests hostName hasHost hm
      ++ neovimContractTests hostName hasHost hm false
      ++ deltaContractTests hostName hasHost hm
    ) expectedDarwinHosts
  );

  # ── #1387: 스모크 검사의 백업 신선도 대상은 유닛 환경 변수로 주입된다. 활성 여부는 추출 전과
  # 같은 옵션(immichBackup·karakeepBackup·backup.enable 인스턴스)을 따르고, 백업 유닛이 있으면 그
  # 유닛이 실제로 쓰는 BACKUP_DIR·INSTANCES를 봐야 한다.
  smokeEnvOf = cfg: cfg.systemd.services.homeserver-smoke-test.environment;
  smokeMirrorWiringOk =
    cfg:
    let
      enabled = cfg.homeserver.immichOriginalsMirror.enable && cfg.homeserver.immich.enable;
      smoke = cfg.systemd.services.homeserver-smoke-test;
      successFile = smoke.environment.IMMICH_ORIGINALS_LAST_SUCCESS_FILE;
    in
    if enabled then
      successFile == cfg.systemd.services.immich-originals-mirror.environment.LAST_SUCCESS_FILE
      && builtins.elem "-${builtins.dirOf successFile}" smoke.serviceConfig.ReadOnlyPaths
    else
      successFile == "";
  smokeBackupWiringOk =
    cfg:
    let
      hs = cfg.homeserver;
      services = cfg.systemd.services;
      smokeEnv = smokeEnvOf cfg;
      dirMatches =
        enable: dir: unit:
        (dir != "") == enable && (!(services ? ${unit}) || dir == services.${unit}.environment.BACKUP_DIR);
      ankiUnit = services.anki-host-backup or null;
      ankiNames =
        if ankiUnit == null then
          [ ]
        else
          map (entry: builtins.head (nixpkgsLib.splitString ":" entry)) (
            nixpkgsLib.splitString " " ankiUnit.environment.INSTANCES
          );
    in
    dirMatches hs.immichBackup.enable smokeEnv.IMMICH_BACKUP_DIR "immich-db-backup"
    && dirMatches hs.karakeepBackup.enable smokeEnv.KARAKEEP_BACKUP_DIR "karakeep-backup"
    && smokeEnv.ANKI_BACKUP_INSTANCES == builtins.concatStringsSep " " ankiNames
    && (ankiUnit == null || smokeEnv.ANKI_BACKUP_ROOT == ankiUnit.environment.BACKUP_DIR);
  # MiniPC는 백업이 모두 켜져 있어 실 config로는 빈 값 분기를 평가하지 못한다. retentionDaysEval처럼
  # extendModules로 옵션만 끈 config를 만든다. extendModules 한 번이 eval-tests 전체 시간을 눈에 띄게
  # 늘리므로 조합은 둘로 줄였다: 두 조합 모두 immich·karakeep 중 한쪽만 꺼야 한쪽 옵션을 다른 쪽
  # 변수에 잘못 건 배선이 드러나고, anki 비활성 두 경로(백업 인스턴스 0개·ankiHost 비활성)를 하나씩 얹는다.
  smokeBackupVariant = modules: (nixosBase.extendModules { inherit modules; }).config;
  # A: Immich·immichBackup 끔 + anki 백업 인스턴스 0개(인스턴스는 두고 backup.enable만 끔)
  smokeImmichAnkiOff = smokeBackupVariant [
    { homeserver.immich.enable = nixpkgsLib.mkForce false; }
    { homeserver.immichBackup.enable = nixpkgsLib.mkForce false; }
    {
      homeserver.ankiHost.instances = nixpkgsLib.mapAttrs (_: _: {
        backup.enable = nixpkgsLib.mkForce false;
      }) nixosCfg.homeserver.ankiHost.instances;
    }
  ];
  # B: 원본 미러·karakeepBackup 끔 + ankiHost 비활성
  smokeKarakeepAnkiOff = smokeBackupVariant [
    { homeserver.immichOriginalsMirror.enable = nixpkgsLib.mkForce false; }
    { homeserver.karakeepBackup.enable = nixpkgsLib.mkForce false; }
    { homeserver.ankiHost.enable = nixpkgsLib.mkForce false; }
  ];
  smokeMirrorTimerOff = smokeBackupVariant [
    { systemd.timers.immich-originals-mirror.enable = nixpkgsLib.mkForce false; }
  ];

  # ── #1369: 백업 대상 HDD(mediaData)가 nofail이라 미마운트여도 부팅은 계속되므로,
  # 백업/미러 유닛이 RequiresMountsFor로 실제 마운트를 실행 전제로 요구하는지 확인한다
  # (미마운트 시 목적지가 루트 파일시스템의 일반 디렉터리가 되어 백업이 SSD에 오기록·성공 오인될 위험).
  immichDbBackup = nixosCfg.systemd.services."immich-db-backup";
  immichOriginalsMirror = nixosCfg.systemd.services."immich-originals-mirror";
  karakeepBackup = nixosCfg.systemd.services."karakeep-backup";
  copypartyService = nixosCfg.systemd.services.podman-copyparty;
  copypartyConfigService = nixosCfg.systemd.services.copyparty-config;
  copypartyDisabledCfg =
    (nixosBase.extendModules {
      modules = [ { homeserver.copyparty.enable = nixpkgsLib.mkForce false; } ];
    }).config;

  # ── #1391: 브리지가 SIGTERM을 받으면 실행 중 요청을 최대
  # SHUTDOWN_DRAIN_TIMEOUT_SEC(소스 기본값)까지 drain한 뒤 스스로 종료한다.
  # 유닛의 TimeoutStopSec이 그 상한보다 짧으면 systemd가 정상 drain이 끝나기 전에
  # SIGKILL을 보내버리므로, 두 값의 대소 관계를 고정한다.
  karakeepSinglefileBridgeSvc = nixosCfg.systemd.services."karakeep-singlefile-bridge";
  karakeepSinglefileBridgeSrc = builtins.readFile ../modules/nixos/programs/docker/karakeep-singlefile-bridge/files/singlefile-bridge.py;
  # 파일 전체에 `.*` 정규식을 걸지 않고 줄 단위로 찾는다. 정의 줄은 정확히 하나여야 한다.
  karakeepSinglefileBridgeDrainDefaultMatches = builtins.filter (m: m != null) (
    map (
      line:
      builtins.match "SHUTDOWN_DRAIN_TIMEOUT_SEC = int\\(os\\.environ\\.get\\(\"SINGLEFILE_BRIDGE_SHUTDOWN_DRAIN_SEC\", \"([0-9]+)\"\\)\\)" line
    ) (nixpkgsLib.splitString "\n" karakeepSinglefileBridgeSrc)
  );
  karakeepSinglefileBridgeDrainDefaultSec =
    if builtins.length karakeepSinglefileBridgeDrainDefaultMatches == 1 then
      builtins.fromJSON (builtins.head (builtins.head karakeepSinglefileBridgeDrainDefaultMatches))
    else
      null;

  # ── headless Anki (#1306): loopback 전용·인스턴스 격리·sync/backup 타이머 계약 고정
  ankiHostCfg = nixosCfg.homeserver.ankiHost;
  ankiRuntimeCheck = flake.checks.x86_64-linux.anki-host-runtime;
  ankiHostLab = nixosCfg.systemd.services."anki-host-lab";
  ankiHostMain = nixosCfg.systemd.services."anki-host-main";
  # #1502: a repository revision alone must not change the running Anki unit.
  # These are evaluation comparisons, not a live deployment/restart test.
  ankiHostMainUnit = cfg: toString cfg.systemd.units."anki-host-main.service".unit;
  ankiHostRevisionOnly =
    (nixosBase.extendModules {
      specialArgs.inputs = flake.inputs // {
        self = flake // {
          rev = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
          dirtyRev = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-dirty";
        };
      };
    }).config;
  ankiHostChangedUnit =
    module: ankiHostMainUnit (nixosBase.extendModules { modules = [ module ]; }).config;
  # An unused derivation attribute changes its identity without building Linux
  # packages on Darwin. Check each actual package-to-unit dependency separately.
  ankiHostPackageChangedUnit = ankiHostChangedUnit {
    nixpkgs.overlays = [
      (_: prev: { anki = prev.anki.overrideAttrs { ankiRestartTest = "package"; }; })
    ];
  };
  ankiHostHelperChangedUnit = ankiHostChangedUnit {
    nixpkgs.overlays = [
      (_: prev: {
        anki-utils = prev.anki-utils // {
          buildAnkiAddon =
            args:
            prev.anki-utils.buildAnkiAddon (
              if builtins.isAttrs args && (args.pname or "") == "anki_host_sync" then
                args // { ankiRestartTest = "helper"; }
              else
                args
            );
        };
      })
    ];
  };
  ankiHostBundleChangedUnit = ankiHostChangedUnit {
    nixpkgs.overlays = [
      (_: prev: {
        runCommand =
          name: args: command:
          prev.runCommand name (
            args // nixpkgsLib.optionalAttrs (name == "anki-managed-types") { ankiRestartTest = "bundle"; }
          ) command;
      })
    ];
  };
  ankiHostSyncMain = nixosCfg.systemd.services."anki-host-sync-main";
  ankiHostSyncMainTimer = nixosCfg.systemd.timers."anki-host-sync-main";
  ankiHostBackup = nixosCfg.systemd.services."anki-host-backup";
  ankiHostBackupTimer = nixosCfg.systemd.timers."anki-host-backup";
  ankiHostPorts = [
    ankiHostCfg.instances.lab.port
    ankiHostCfg.instances.lab.helperPort
    ankiHostCfg.instances.main.port
    ankiHostCfg.instances.main.helperPort
  ];
  ankiHostPortsUnique =
    builtins.length ankiHostPorts == builtins.length (nixpkgsLib.unique ankiHostPorts);
  ankiHostSyncMainBootstrap = nixosCfg.systemd.services."anki-host-sync-main-bootstrap";
  ankiHostPortsDisjointFromHomeserver = builtins.all (p: !(builtins.elem p allPorts)) ankiHostPorts;
  ankiHostHardeningOk =
    svc:
    svc.serviceConfig.NoNewPrivileges == true
    && svc.serviceConfig.PrivateTmp == true
    && svc.serviceConfig.ProtectSystem == "strict"
    && svc.serviceConfig.ProtectHome == true
    && svc.serviceConfig.User == constants.ankiHost.user
    && svc.serviceConfig.MemoryMax == "1G";
  # AnkiConnect 바인딩 주소는 애드온 config로 store에 bake되므로 헬퍼 애드온은 코드 상수로,
  # AnkiConnect는 모듈 소스 문자열로 loopback 고정을 검사한다 (평가 결과 속성이 아니라 소스 핀).
  ankiHostLoopbackSourcePinned =
    nixpkgsLib.hasInfix "webBindAddress = \"127.0.0.1\"" (
      builtins.readFile ../modules/nixos/programs/anki-host/default.nix
    )
    && nixpkgsLib.hasInfix "BIND = \"127.0.0.1\"" (
      builtins.readFile ../modules/nixos/programs/anki-host/sync-addon/__init__.py
    );
  ankiHostRunsOffscreen = svc: svc.environment.QT_QPA_PLATFORM == "offscreen";
  # 타임아웃 사다리 (constants.ankiHost 단일 소스): 애드온 < 스크립트 curl < 유닛
  ankiHostSecs = s: nixpkgsLib.toInt (nixpkgsLib.removeSuffix "s" s);
  ankiHostPow2 = k: nixpkgsLib.foldl' (x: _: x * 2) 1 (nixpkgsLib.range 1 k);
  ankiHostBackoffTotalSecs =
    constants.ankiHost.backoffSecs * (ankiHostPow2 (constants.ankiHost.maxRetries - 1) - 1);
  ankiHostReadyWorstSecs =
    constants.ankiHost.readyWaitTries
    * (constants.ankiHost.readyProbeTimeoutSecs + constants.ankiHost.readyWaitSecs);
  # sync 스크립트 최악: 준비 대기 + busy 응답·대기(스크립트 전체 예산) + sync 시도 maxRetries×curl + 백오프 합
  ankiHostSyncWorstSecs =
    ankiHostReadyWorstSecs
    + constants.ankiHost.busyRetries * constants.ankiHost.helperBusyWaitSecs
    + (constants.ankiHost.busyRetries - 1) * constants.ankiHost.busyRetrySecs
    + constants.ankiHost.maxRetries * constants.ankiHost.helperCurlMaxTimeSecs
    + ankiHostBackoffTotalSecs;
  # backup 스크립트 최악(인스턴스당): 준비 대기 + busy 재시도 + export 1회
  ankiHostBackupWorstSecs =
    ankiHostReadyWorstSecs
    +
      (constants.ankiHost.busyRetries - 1)
      * (constants.ankiHost.helperBusyWaitSecs + constants.ankiHost.busyRetrySecs)
    + constants.ankiHost.helperCurlMaxTimeSecs;
  # 스크립트 소스가 `${VAR:?}`로 요구하는 env 이름 집합 — nix 배선(helper-script.nix·sync.nix·backup.nix)이 빠뜨리면
  # 실행 시점에만 죽으므로 여기서 소스와 유닛 environment를 직접 대조한다.
  # 정규식은 POSIX ERE 이식성 때문에 괄호식으로 쓴다 — `\{`·`\?` 이스케이프는 Linux(libstdc++)에서 invalid regular expression (CI 실측)
  ankiHostRequiredEnv =
    src:
    nixpkgsLib.unique (
      builtins.filter (name: name != "CREDENTIALS_DIRECTORY") (
        map builtins.head (builtins.filter builtins.isList (builtins.split "[$][{]([A-Z_]+):[?][}]" src))
      )
    );
  ankiHostHelperCallRequired = ankiHostRequiredEnv (
    builtins.readFile ../modules/nixos/programs/anki-host/files/lib/helper-call.sh
  );
  ankiHostSyncScriptRequired = ankiHostRequiredEnv (
    builtins.readFile ../modules/nixos/programs/anki-host/files/anki-host-sync.sh
  );
  ankiHostBackupScriptRequired = ankiHostRequiredEnv (
    builtins.readFile ../modules/nixos/programs/anki-host/files/anki-host-backup.sh
  );
  ankiHostEnvCovers = unit: names: builtins.all (v: unit.environment ? ${v}) names;
  # 공용 헬퍼 env를 constants에서 독립 재계산 — 두 유닛이 같은 값을 주입해야 한다
  ankiHostHelperEnv = {
    HELPER_CURL_MAX_TIME = toString constants.ankiHost.helperCurlMaxTimeSecs;
    READY_WAIT_TRIES = toString constants.ankiHost.readyWaitTries;
    READY_WAIT_SECS = toString constants.ankiHost.readyWaitSecs;
    READY_PROBE_TIMEOUT = toString constants.ankiHost.readyProbeTimeoutSecs;
    BUSY_RETRIES = toString constants.ankiHost.busyRetries;
    BUSY_RETRY_SECS = toString constants.ankiHost.busyRetrySecs;
    STATE_OWNER = constants.ankiHost.user;
    STATE_GROUP = constants.ankiHost.user;
  };
  ankiHostEnvMatches =
    unit:
    builtins.all (k: unit.environment.${k} == ankiHostHelperEnv.${k}) (
      builtins.attrNames ankiHostHelperEnv
    );
  # 사다리 부등식 + 애드온·스크립트 상수 env가 constants 값과 일치
  ankiHostLadderOk =
    constants.ankiHost.helperMainTimeoutSecs + constants.ankiHost.helperBusyWaitSecs
    < constants.ankiHost.helperCurlMaxTimeSecs
    &&
      ankiHostMain.environment.ANKI_HOST_MAIN_TIMEOUT_SECS
      == toString constants.ankiHost.helperMainTimeoutSecs
    &&
      ankiHostMain.environment.ANKI_HOST_BUSY_WAIT_SECS == toString constants.ankiHost.helperBusyWaitSecs
    &&
      ankiHostMain.environment.ANKI_HOST_QUERY_TIMEOUT_SECS
      == toString constants.ankiHost.helperQueryTimeoutSecs
    && ankiHostSyncMain.environment.MAX_RETRIES == toString constants.ankiHost.maxRetries
    && ankiHostSyncMain.environment.BACKOFF_SECS == toString constants.ankiHost.backoffSecs
    &&
      ankiHostMain.environment.ANKI_HOST_GUARD_MIN_RETAIN_PCT
      == toString constants.ankiHost.syncGuardMinRetainPct;
  # 유닛 예산 ≥ 스크립트 최악 실행 시간 — 같은 상수에서 독립 재계산
  ankiHostBudgetOk =
    ankiHostSecs ankiHostSyncMain.serviceConfig.TimeoutStartSec >= ankiHostSyncWorstSecs
    && ankiHostSecs ankiHostBackup.serviceConfig.TimeoutStartSec >= ankiHostBackupWorstSecs;
  # 공용 헬퍼 env가 두 유닛에 같은 값으로 주입되고, 세 스크립트 소스의 `${VAR:?}` 요구 집합을 유닛 environment가 전부 덮는다
  ankiHostEnvSetsOk =
    ankiHostEnvMatches ankiHostSyncMain
    && ankiHostEnvMatches ankiHostBackup
    && builtins.all (v: ankiHostHelperEnv ? ${v}) ankiHostHelperCallRequired
    && ankiHostEnvCovers ankiHostSyncMain (ankiHostHelperCallRequired ++ ankiHostSyncScriptRequired)
    && ankiHostEnvCovers ankiHostBackup (ankiHostHelperCallRequired ++ ankiHostBackupScriptRequired);
  ankiHostImportExclusionAssertion = builtins.any (
    x: nixpkgsLib.hasInfix "allowImport and sync.enable are mutually exclusive" x.message
  ) nixosCfg.assertions;
  ankiHostSingleAccountAssertion = builtins.any (
    a: nixpkgsLib.hasInfix "single AnkiWeb credential" a.message
  ) nixosCfg.assertions;
  # 원격 MCP 서버
  ankiMcpCfg = nixosCfg.homeserver.ankiMcp;
  ankiMcpSvc = nixosCfg.systemd.services."anki-mcp";
  ankiMcpWire = nixosCfg.systemd.services."anki-mcp-tailscale";
  smokeSvc = nixosCfg.systemd.services.homeserver-smoke-test;
  tsServeSrc = builtins.readFile ../modules/nixos/programs/tailscale.nix;
  ankiMcpModuleSrc = builtins.readFile ../modules/nixos/programs/anki-mcp/default.nix;
  ankiMcpServerSrc = builtins.readFile ../modules/nixos/programs/anki-mcp/src/anki_mcp/server.py;
  ankiMcpFqdn = constants.network.minipcTailnetFqdn;
  ankiMcpLegacyFunnel = toString constants.network.ports.ankiMcpLegacyFunnel;
  ankiMcpTunnel = nixosCfg.services.cloudflared.tunnels.${constants.ankiMcp.tunnelId};
  ankiMcpTunnelSvc = nixosCfg.systemd.services."cloudflared-tunnel-${constants.ankiMcp.tunnelId}";
  ankiMcpApprovalPublic = toString constants.network.ports.ankiMcpApprovalPublic;
  # ═══════════════════════════════════════════════════════════════
  # 테스트 실행
  # ═══════════════════════════════════════════════════════════════

  # NixOS home-manager 사용자 config — HM 레벨 계약(agenix 등) 검증이 공유하는 바인딩.
  nixosHm = nixosCfg.home-manager.users.${constants.username or "greenhead"};

  # ── private job runner (#1135): generic 계약(unit 경로·hardening·bounded
  # timeout·sync cadence·linger) 고정 — 작업 실체는 기기 로컬 소유라 여기 없다.
  pjTemplate = nixosCfg.systemd.user.services."private-job@";
  pjSync = nixosCfg.systemd.user.services."private-jobs-sync";
  pjSyncTimer = nixosCfg.systemd.user.timers."private-jobs-sync";
  pjHardeningOk =
    svc:
    svc.serviceConfig.UMask == "0077"
    && svc.serviceConfig.NoNewPrivileges == true
    && svc.serviceConfig.PrivateTmp == true
    && svc.serviceConfig.ProtectSystem == "full"
    && svc.serviceConfig.KillMode == "control-group";
  # RestrictNamespaces는 의도적으로 미적용이다 — 일부 작업의 하위 도구가 user
  # namespace를 요구한다 (모듈 주석의 결정을 여기서 고정: 켜면 이 테스트가 깨져
  # 의도적 재결정을 강제한다).
  pjNoNamespaceRestriction =
    !(pjTemplate.serviceConfig ? RestrictNamespaces) && !(pjSync.serviceConfig ? RestrictNamespaces);
  pjBoundedTimeout =
    pjTemplate.serviceConfig.TimeoutStartSec == "8h" && pjSync.serviceConfig.TimeoutStartSec == "5min";
  pjLingerOn = nixosCfg.users.users.${constants.username or "greenhead"}.linger or false;

  # systemd 서비스 전체(시스템·사용자)를 serviceConfig 오배치 기준으로 훑는다.
  nixosServiceSets = [
    nixosCfg.systemd.services
    nixosCfg.systemd.user.services
  ];
  servicesMatching =
    pred:
    builtins.concatMap (
      services: builtins.filter (name: pred services.${name}) (builtins.attrNames services)
    ) nixosServiceSets;

  # [Unit] 섹션 전용 키. serviceConfig에 넣으면 [Service]로 생성되어 systemd가 "Unknown key"로
  # 버리므로 조건·의존성이 조용히 사라진다. StartLimit*는 [Service] 호환 키가 남아 있어 제외한다.
  isSystemdUnitOnlyKey =
    key:
    nixpkgsLib.hasPrefix "Condition" key
    || nixpkgsLib.hasPrefix "Assert" key
    || builtins.elem key [
      "Description"
      "Documentation"
      "Wants"
      "Requires"
      "Requisite"
      "BindsTo"
      "PartOf"
      "Upholds"
      "Conflicts"
      "Before"
      "After"
      "OnFailure"
      "OnSuccess"
      "RequiresMountsFor"
      "WantsMountsFor"
      "DefaultDependencies"
    ];
  servicesMisplacingUnitKeys = servicesMatching (
    svc: builtins.any isSystemdUnitOnlyKey (builtins.attrNames svc.serviceConfig)
  );

  # serviceConfig.Environment 값은 그대로 Environment= 줄이 되어 systemd가 따옴표 밖 공백에서 할당을
  # 쪼갠다. 따옴표 구간을 지운 나머지에 공백이 있으면 위반이다 (environment attrset은 NixOS가 감싼다).
  hasUnquotedWhitespace =
    value:
    let
      unquoted = builtins.concatStringsSep "" (
        builtins.filter builtins.isString (builtins.split "\"[^\"]*\"|'[^']*'" (toString value))
      );
    in
    builtins.length (builtins.split "[[:space:]]" unquoted) > 1;
  servicesSplittingEnvironment = servicesMatching (
    svc: builtins.any hasUnquotedWhitespace (nixpkgsLib.toList (svc.serviceConfig.Environment or [ ]))
  );

  # podman --memory 값(단위 없음=바이트)을 MiB로 환산한다.
  meiliMemoryLimitMatches = builtins.filter (match: match != null) (
    map (builtins.match "--memory=([0-9]+)([bkmgBKMG]?)") containers.karakeep-meilisearch.extraOptions
  );
  podmanMemoryMiB =
    match:
    let
      amount = builtins.fromJSON (builtins.elemAt match 0);
      unit = nixpkgsLib.toLower (builtins.elemAt match 1);
    in
    if unit == "g" then
      amount * 1024
    else if unit == "m" then
      amount
    else if unit == "k" then
      amount / 1024
    else
      amount / 1048576;

  diskoDiskDevices = map (disk: disk.device) (builtins.attrValues nixosCfg.disko.devices.disk);

  # assert 헬퍼: 메시지와 함께 assertion
  check =
    msg: cond: rest:
    if cond then rest else builtins.throw "EVAL TEST FAILED: ${msg}";

  # 테스트 리스트: { name, cond } 형태 — 순서대로 평가
  tests = [
    {
      name = "Test K1: NixOS 6.18 LTS 커널의 최소 버전 유지";
      cond =
        nixpkgsLib.versions.majorMinor nixosCfg.boot.kernelPackages.kernel.version == "6.18"
        && nixpkgsLib.versionAtLeast nixosCfg.boot.kernelPackages.kernel.version "6.18.56";
    }
    {
      name = "Test PH1: NixOS service-lib의 stdin-config Pushover helper와 strict 소비자 배선";
      cond =
        serviceLibHasPushover nixosBase.pkgs
        &&
          builtins.all
            (
              name:
              nixosCfg.systemd.services.${name}.environment.SERVICE_LIB == toString (serviceLibFor nixosBase.pkgs)
            )
            [
              "temp-monitor"
              "pushover-purge-reminder"
              "karakeep-fallback-sync"
              "claude-rc-ensure"
              "codex-remote-control-ensure"
            ];
    }
    {
      name = "Test PH2: 두 Darwin 호스트의 Claude RC도 공용 service-lib Pushover helper 사용";
      cond = builtins.all (
        name:
        let
          host = darwinCfgs.${name};
          home = builtins.head (builtins.attrValues host.config.home-manager.users);
        in
        serviceLibHasPushover host.pkgs
        &&
          home.launchd.agents.claude-rc-ensure.config.EnvironmentVariables.SERVICE_LIB
          == toString (serviceLibFor host.pkgs)
      ) expectedDarwinHosts;
    }
    {
      name = "Test 0: minipcTailscaleIP(${minipcTailscaleIP})가 Tailscale CGNAT 범위(100.64-127.x.x.x)이어야 함";
      cond = isTailscaleCGNAT;
    }
    {
      name = "Test 1: 포트 충돌 없음 — homeserver 서비스 포트가 모두 고유해야 함 (${toString (builtins.length allPorts)}개 포트, ${toString uniquePorts}개 고유)";
      cond = builtins.length allPorts == uniquePorts;
    }
    {
      name = "Test 2a: 컨테이너 포트가 모두 127.0.0.1에 바인딩 + host network 컨테이너의 ports는 비어야 함";
      cond = allPortsLocalhost;
    }
    {
      name = "Test 2b: extraOptions에 -p/--publish로 포트 우회 노출 금지";
      cond = noExtraPublish;
    }
    {
      name = "Test 2c: --network=host는 allowlist(${builtins.concatStringsSep ", " hostNetworkAllowlist})만 허용 — 현재 host network: [${builtins.concatStringsSep ", " hostNetworkContainers}]";
      cond = allHostNetworkAllowed;
    }
    {
      name = "Test 2d: host network allowlist의 모든 항목이 실제로 host network를 사용해야 함";
      cond = allAllowlistUsed;
    }
    {
      name = "Test 2e: uptime-kuma(host network)의 UPTIME_KUMA_HOST가 127.0.0.1이어야 함 (0.0.0.0이면 LAN 노출)";
      cond = uptimeKumaLocalhostOnly;
    }
    {
      name = "Test CE1: Caddy 자격 생성 유닛은 비공개 umask와 동일 생성 본체·경로를 사용해야 함";
      cond =
        (caddyEnv.serviceConfig.UMask or "") == "0077"
        && nixpkgsLib.hasInfix (builtins.readFile ../modules/nixos/programs/caddy-env/files/generate-env.sh) caddyEnv.serviceConfig.ExecStart.drvAttrs.text
        && nixpkgsLib.hasInfix "CADDY_TOKEN_FILE=${nixpkgsLib.escapeShellArg nixosCfg.age.secrets.cloudflare-dns-api-token.path}" caddyEnv.serviceConfig.ExecStart.drvAttrs.text
        && nixpkgsLib.hasInfix "CADDY_ENV_FILE=${nixpkgsLib.escapeShellArg caddyService.serviceConfig.EnvironmentFile}" caddyEnv.serviceConfig.ExecStart.drvAttrs.text;
    }
    {
      name = "Test CE2: Caddy 생성·소비 유닛의 기존 암호문 트리거와 실행 순서를 보존해야 함";
      cond =
        caddyEnv.restartTriggers == [ caddyTokenCiphertext ]
        && caddyService.restartTriggers == [ caddyTokenCiphertext ]
        && caddyEnv.serviceConfig.Type == "oneshot"
        && caddyEnv.serviceConfig.RemainAfterExit
        && builtins.elem "caddy.service" caddyEnv.before
        && builtins.elem "caddy-env.service" caddyService.after
        && builtins.elem "caddy-env.service" caddyService.wants;
    }
    {
      name = "Test 3a: Caddy virtualHosts가 비어있지 않아야 함 (vacuous truth 방지)";
      cond = hasVhosts;
    }
    {
      name = "Test 3b: 모든 Caddy virtualHost의 listenAddresses가 [${minipcTailscaleIP}]이어야 함";
      cond = allVhostsTailscaleOnly;
    }
    {
      # Opus 피드백: services.caddy.extraConfig로 site block을 직접 추가하면
      # listenAddresses/default_bind 제약을 모두 우회 가능
      name = "Test 3c: Caddy extraConfig가 비어야 함 (site block 직접 추가로 바인딩 우회 방지)";
      cond = caddyExtraConfig == "";
    }
    {
      # Opus 피드백: vhost extraConfig 내부의 `bind` 디렉티브는 listenAddresses를 오버라이드
      name = "Test 3d: Caddy vhost extraConfig에 bind 디렉티브가 없어야 함 (listenAddresses 우회 방지)";
      cond = noBindInVhosts;
    }
    {
      name = "Test 3e: 모든 subdomain에 대응하는 Caddy virtualHost가 존재해야 함";
      cond = allSubdomainsHaveVhosts;
    }
    {
      name = "Test 3f: homeserver 포트 override 시 Immich·Uptime Kuma·Copyparty의 Caddy 대상이 각각 새 포트를 따라야 함";
      cond =
        caddyProxyPorts caddyPortOverrideCfg "immich" == [ "9999" ]
        && caddyProxyPorts caddyPortOverrideCfg "uptimeKuma" == [ "9998" ]
        && caddyProxyPorts caddyPortOverrideCfg "copyparty" == [ "9997" ];
    }
    {
      name = "Test 3g: Karakeep 포트 override 시 archive-assets·default handle은 새 포트를, SingleFile handle은 기존 별도 브리지 포트를 따라야 함";
      cond =
        caddyProxyPorts caddyPortOverrideCfg "karakeep" == [
          "9996"
          (toString nixosCfg.homeserver.karakeepSinglefileBridge.port)
          "9996"
        ]
        &&
          caddyPortOverrideCfg.homeserver.karakeepSinglefileBridge.port
          == nixosCfg.homeserver.karakeepSinglefileBridge.port;
    }
    {
      name = "Test 3h: Caddy 포트 override와 함께 네 backend의 loopback binding·UPTIME_KUMA_PORT도 같은 포트로 바뀌어야 함";
      cond =
        caddyPortOverrideContainers.immich-server.ports == [ "127.0.0.1:9999:2283" ]
        && caddyPortOverrideContainers.uptime-kuma.ports == [ ]
        && caddyPortOverrideContainers.uptime-kuma.environment.UPTIME_KUMA_HOST == "127.0.0.1"
        && caddyPortOverrideContainers.uptime-kuma.environment.UPTIME_KUMA_PORT == "9998"
        && caddyPortOverrideContainers.copyparty.ports == [ "127.0.0.1:9997:3923" ]
        && caddyPortOverrideContainers.karakeep.ports == [ "127.0.0.1:9996:3000" ];
    }
    {
      name = "Test 4a: Caddy globalConfig에 default_bind ${minipcTailscaleIP}가 포함되어야 함 (줄 끝까지 정확 매칭, 다중 주소 방지)";
      cond = hasDefaultBind;
    }
    {
      # Codex 피드백: default_bind가 중복되면 Caddy는 마지막 값을 사용하므로,
      # 다른 모듈이 default_bind 0.0.0.0을 추가해도 기존 테스트가 통과할 수 있음
      name = "Test 4b: Caddy globalConfig에 default_bind가 정확히 1번만 나타나야 함 (중복 시 마지막 값으로 바인딩 우회 가능)";
      cond = singleDefaultBind;
    }
    {
      # openssh는 LAN 노출 시 brute-force 표면이 되므로, 다른 openFirewall 서비스보다 중요
      name = "Test 5a: openssh.openFirewall이 false이어야 함 (true이면 LAN에서 SSH 접근 가능)";
      cond = nixosCfg.services.openssh.openFirewall == false;
    }
    # ── 1Password vault 이름 hard pin ────────────────
    # constants.nix 변경 시 GUI vault 이름과의 정합성 회귀 감지
    {
      name = "Test 5b-2: constants.onePassword.vaults.automation이 \"Automation\"이어야 함";
      cond = constants.onePassword.vaults.automation == "Automation";
    }
    # op_get account resolution이 의존하는 account 문자열 drift 감지
    {
      name = "Test 5b-3: constants.onePassword.account가 \"my.1password.com\"이어야 함";
      cond = constants.onePassword.account == "my.1password.com";
    }
    # ── opnix SA token materialization 보안 회귀 핀 ──
    {
      name = "Test 5b-4: homeserver.opnix.enable 시 services.onepassword-secrets.enable이 true여야 함";
      cond = nixosCfg.homeserver.opnix.enable && opnixCfg.enable;
    }
    {
      name = "Test 5b-5: opnix githubPat이 tmpfs(/run/opnix/<user>/github-pat)에 matching-user-owned 0400으로 materialize되어야 함 (path: ${opnixGithubPat.path}, mode: ${opnixGithubPat.mode}, owner: ${opnixGithubPat.owner})";
      cond =
        opnixGithubPatPathMatch != null
        && opnixGithubPat.mode == "0400"
        && opnixGithubPat.owner != "root"
        && opnixGithubPat.owner == opnixGithubPatExpectedOwner;
    }
    {
      name = "Test 5b-6: opnix githubPat reference가 op://Automation/github-pat/token이어야 함";
      cond =
        opnixGithubPat.reference == "op://${constants.onePassword.vaults.automation}/github-pat/token";
    }
    {
      # opnix-secrets.service가 tokenFile을 0640 root:onepassword-secrets로 강제하므로 agenix도 동일 선언.
      name = "Test 5b-7: opnix SA tokenFile(agenix)이 0640 root:onepassword-secrets여야 함 (권한 경합 제거)";
      cond =
        opnixTokenSecret.mode == "0640"
        && opnixTokenSecret.owner == "root"
        && opnixTokenSecret.group == "onepassword-secrets";
    }
    {
      # users를 비워 onepassword-secrets group 멤버를 0으로 유지 → 실질 root-only.
      name = "Test 5b-8: opnix users 옵션이 비어야 함 (token group readable이 일반 user로 확산 방지)";
      cond = opnixCfg.users == [ ];
    }
    {
      # gh wrapper(shell/nixos.nix)가 정확한 파일명에 의존 + parent dir 0700 hardening 회귀 방지.
      name = "Test 5b-9: opnix per-user tmpfiles dir이 0700으로 pre-create되어야 함";
      cond = builtins.any (
        rule: builtins.match "d /run/opnix/[^ ]+ 0700 [^ ]+ users -" rule != null
      ) opnixTmpfilesRules;
    }
    {
      name = "Test 5b-10: SA health check runs hourly with bounded root service and no fake expiry record";
      cond =
        nixosCfg.systemd.timers.opnix-health-check.timerConfig.OnCalendar == "hourly"
        && nixosCfg.systemd.services.opnix-health-check.serviceConfig.TimeoutStartSec == 90
        && nixosCfg.systemd.services.opnix-health-check.serviceConfig.StateDirectoryMode == "0700"
        && !(nixosCfg.systemd.timers ? opnix-rotate-check)
        && !(nixosCfg.environment.etc ? opnix-service-account-expiry);
    }
    {
      name = "Test 5b-11: personal Mac SA health check is hourly; work Mac is excluded";
      cond =
        let
          personal = darwinCfgs.greenhead-MacBookPro.config.home-manager.users.greenhead;
          work = darwinCfgs.work-MacBookPro.config.home-manager.users.glen;
        in
        personal.launchd.agents.opnix-health-mac.config.StartInterval == 3600
        && personal.launchd.agents.opnix-health-mac.config.RunAtLoad
        && !(personal.launchd.agents ? opnix-rotate-mac)
        && !(personal.home.file ? ".config/op/sa-expiry-mac")
        && !(work.launchd.agents ? opnix-health-mac);
    }
    {
      # Codex 피드백: SSH 경화 설정은 Tailscale 경계와 독립적인 보안 레이어
      name = "Test 5c: openssh PermitRootLogin이 'no'이어야 함";
      cond = nixosCfg.services.openssh.settings.PermitRootLogin == "no";
    }
    {
      name = "Test 5d: openssh PasswordAuthentication이 false이어야 함 (공개키만 허용)";
      cond = nixosCfg.services.openssh.settings.PasswordAuthentication == false;
    }
    {
      # 무인 headless 키(#1094 C안)의 blast radius 제한 회귀 핀 — from=(Mac Tailscale IP)로
      # 출발지를 제한하고 no-*-forwarding으로 포워딩(피벗)을 차단하는 옵션이 authorized_keys
      # 엔트리에 반드시 함께 있어야 한다. 이 옵션이 빠지면 headless 키가 무제한 신원이 된다.
      name = "Test 5e: minipc headless authorized_key에 from=(Mac IP) + no-forwarding 제한이 있어야 함";
      cond =
        let
          keys = nixosCfg.users.users.greenhead.openssh.authorizedKeys.keys;
          hl = builtins.filter (k: nixpkgsLib.hasInfix "minipc-headless" k) keys;
        in
        builtins.length hl == 1
        && nixpkgsLib.hasInfix ''from="${constants.network.macbookTailscaleIP}"'' (builtins.head hl)
        && nixpkgsLib.hasInfix "no-port-forwarding" (builtins.head hl)
        && nixpkgsLib.hasInfix "no-agent-forwarding" (builtins.head hl)
        && nixpkgsLib.hasInfix "no-X11-forwarding" (builtins.head hl);
    }
    {
      # setgid utmp wrapper는 이를 켜던 원격 셸 모듈을 퇴역하며 없앴다 (#1454).
      # 다시 생기면 어느 모듈이 켰는지 확인하고, 의도한 것이면 이 테스트와 함께 재결정한다.
      name = "Test 5f: security.wrappers에 utempter(setgid utmp)가 없어야 함";
      cond = !(nixosCfg.security.wrappers ? utempter);
    }
    {
      name = "Test 5g: NixOS wheel 그룹 sudo가 비밀번호를 요구하지 않아야 함 (TTY 없는 비대화형 SSH·nrs가 sudo를 실행)";
      cond = nixosCfg.security.sudo.wheelNeedsPassword == false;
    }
    {
      name = "Test 6a: networking.firewall.enable이 true이어야 함";
      cond = fw.enable;
    }
    {
      name = "Test 6b: allowedTCPPorts가 비어야 함 (모든 TCP는 trustedInterfaces로만 허용)";
      cond = noTcpPortsOpen;
    }
    {
      name = "Test 6c: allowedTCPPortRanges가 비어야 함";
      cond = fw.allowedTCPPortRanges == [ ];
    }
    {
      # Codex 피드백: tailscale0 존재도 강제 (빈 리스트나 lo만 있으면 VPN 접근 불가)
      name = "Test 6d: trustedInterfaces에 tailscale0 필수 + 안전한 인터페이스만 허용 (현재: [${builtins.concatStringsSep ", " fw.trustedInterfaces}])";
      cond =
        builtins.elem "tailscale0" fw.trustedInterfaces
        && builtins.all (
          iface:
          builtins.elem iface [
            "tailscale0"
            "lo" # loopback — 트래픽이 머신 외부로 나가지 않으므로 안전
          ]
        ) fw.trustedInterfaces;
    }
    {
      name = "Test 6e: allowedUDPPorts에 Tailscale 포트(${toString tailscalePort})만 허용";
      cond = fw.allowedUDPPorts == [ tailscalePort ];
    }
    {
      name = "Test 6f: allowedUDPPortRanges가 비어야 함";
      cond = fw.allowedUDPPortRanges == [ ];
    }
    {
      name = "Test 6g: 인터페이스별 포트는 Podman 브리지의 DNS(53/tcp, 53/udp)만 허용";
      cond = interfacePortsMatchAllowlist;
    }
    {
      name = "Test 6g-2: Podman DNS 예외에 지정한 인터페이스 패턴이 방화벽 설정에 존재해야 함";
      cond = allSafeInterfaceKeysExist;
    }
    {
      name = "Test 6h: 수동 방화벽 규칙 없음 (extraInputRules, extraForwardRules 비어야 함)";
      cond = noRawFirewallRules;
    }
    {
      name = "Test 6i: extraCommands/extraStopCommands allowlist 검증 (nixos-fw-accept 허용: ${toString expectedFwAcceptCount}건, 실제: ${toString fwAcceptCount}건, karakeep webhook port ${toString karakeepNotifyCfg.webhookPort})";
      cond = extraCommandsAllowed;
    }
    {
      name = "Test 6j: 역방향 경로 검사가 strict여야 함 (input 업데이트 시 기본값 완화 방지)";
      cond = fw.checkReversePath == true;
    }
    {
      # "server"는 서버 측 IP forwarding을 활성화한다. subnet/exit node 광고는
      # 별도 Tailscale 설정이며, 이 값 검사로 광고 여부를 보장하지 않는다.
      name = "Test 7a: Tailscale useRoutingFeatures가 server이어야 함 (서버 측 forwarding 유지)";
      cond = nixosCfg.services.tailscale.useRoutingFeatures == "server";
    }
    # 셸 startup 최적화 회귀 lock — modules/nixos/configuration.nix.
    # darwin D10-D12와 같은 불변식 쌍을 NixOS에도 잠근다. 타이밍이 아닌 config-level만 검증
    # (결정론적, 부하 무관). 이 호스트 실측으로 동일 병리를 확인했다: /etc/zshrc의 compinit이
    # home-manager 사용자 compinit과 중복 실행되고, prompt suse는 Starship이 덮어써 사문이다.
    {
      name = "Test 8a: NixOS 시스템 compinit 중복 제거 — enableGlobalCompInit이 false여야 함";
      cond = nixosCfg.programs.zsh.enableGlobalCompInit == false;
    }
    {
      name = "Test 8b: NixOS 사문 promptinit 제거 — promptInit이 빈 문자열이어야 함 (Starship이 프롬프트를 덮어씀)";
      cond = nixosCfg.programs.zsh.promptInit == "";
    }
    {
      # 8a가 시스템 compinit을 제거하므로 사용자 compinit이 유일 정본이 되어야 한다.
      # 부정 불변식(8a)과 긍정 불변식(이 테스트)을 한 쌍으로 잠가 단일-정본 추상화를 보호한다.
      # 검증 대상 enableCompletion/completionInit은 이 repo가 명시 설정하지 않고 home-manager
      # 업스트림 기본값에 의존한다 — repo를 grep해도 설정이 안 나오는 이유다. 깨지면
      # (enableCompletion=false / oh-my-zsh·prezto 도입 / 업스트림 변경) 이 호스트의 셸 completion이
      # 전면 사망하므로 framework 기본값을 의도적으로 잠근다.
      name = "Test 8c: NixOS 시스템 compinit 제거의 짝 — 사용자(home-manager) compinit이 단일 정본으로 존재해야 함";
      cond =
        let
          # NixOS에는 darwin의 system.primaryUser 옵션이 없으므로 home-manager.users의 실제 키를
          # 사용한다(이 호스트는 사용자 1명 — 늘어나면 이 단언이 먼저 깨져 재검토를 강제한다).
          hmUsers = builtins.attrNames nixosCfg.home-manager.users;
          hmZsh = nixosCfg.home-manager.users.${builtins.head hmUsers}.programs.zsh;
        in
        builtins.length hmUsers == 1
        && hmZsh.enableCompletion
        # builtins.match는 전체-문자열 앵커(부분 매치 아님)라 .* 래핑이 필요하고, POSIX ERE의 `.`은
        # newline을 매치하지 않아 completionInit이 멀티라인이면 전체 매치가 실패하므로 newline을
        # 공백으로 평탄화한다(현 HM 기본값은 단일 라인이라 평탄화는 방어적 no-op).
        #
        # `compinit` 부분 문자열이 아니라 초기화 시퀀스 전체를 요구한다. 부분 문자열만 보면
        # `# compinit은 나중에` 같은 주석이나 compinit을 실제로 호출하지 않는 값도 통과해,
        # "사용자 compinit이 단일 정본으로 살아있다"는 이 테스트의 불변식이 헐거워진다.
        # 현 HM 기본값(실측: `autoload -U compinit && compinit`)과 정확히 대응하며, 업스트림이
        # 이 시퀀스를 바꾸면 의도대로 여기서 먼저 깨져 재검토를 강제한다.
        &&
          builtins.match ".*autoload -U compinit && compinit.*" (
            builtins.replaceStrings [ "\n" ] [ " " ] hmZsh.completionInit
          ) != null;
    }
    {
      name = "Test DK1: disko 포맷 대상 디스크는 NVMe 장치 하나뿐이어야 함 — 미디어 HDD는 disko 밖에서 보존 (현재: [${builtins.concatStringsSep ", " diskoDiskDevices}])";
      cond =
        builtins.length diskoDiskDevices == 1
        && builtins.match "/dev/nvme[0-9]+n[0-9]+" (builtins.head diskoDiskDevices) != null;
    }
    {
      name = "Test SD1: systemd serviceConfig에 Condition*·Assert*·의존성 같은 [Unit] 전용 키가 없어야 함 — [Service]로 생성되어 무시됨 (위반: [${builtins.concatStringsSep ", " servicesMisplacingUnitKeys}])";
      cond = servicesMisplacingUnitKeys == [ ];
    }
    {
      name = "Test SD2: systemd serviceConfig.Environment 값에 따옴표 밖 공백이 없어야 함 — 공백에서 할당이 쪼개지므로 environment attrset 사용 (위반: [${builtins.concatStringsSep ", " servicesSplittingEnvironment}])";
      cond = servicesSplittingEnvironment == [ ];
    }
    {
      name = "Test KM1: Karakeep Meilisearch 메모리 한도는 --memory 하나로 1g(1GiB) 이상이어야 함 — 512MB에서 OOM 재시작 루프로 Karakeep 502";
      cond =
        builtins.length meiliMemoryLimitMatches == 1
        && podmanMemoryMiB (builtins.head meiliMemoryLimitMatches) >= 1024;
    }
    {
      name = "Test IM1: Immich ML 이미지는 접미사 없는 고정 버전 태그(CPU 빌드)여야 함 — OpenVINO 빌드는 OOM (현재: ${containers.immich-ml.image})";
      cond =
        builtins.match "ghcr\\.io/immich-app/immich-machine-learning:v[0-9]+\\.[0-9]+\\.[0-9]+" containers.immich-ml.image
        != null;
    }
    {
      name = "Test MS1: NixOS mise는 MISE_ALL_COMPILE·MISE_NODE_COMPILE을 \"0\"으로 고정해야 함 — 소스 빌드 대신 사전 빌드 바이너리 사용";
      cond =
        nixosHm.home.sessionVariables.MISE_ALL_COMPILE == "0"
        && nixosHm.home.sessionVariables.MISE_NODE_COMPILE == "0";
    }
  ]
  ++ [
    {
      name = "Test D9: unexpected Darwin host가 없어야 함 (현재 unexpected: [${builtins.concatStringsSep ", " unexpectedDarwinHosts}])";
      cond = unexpectedDarwinHosts == [ ];
    }
    {
      name = "Test PJ1: private-job@ template·sync unit이 존재하고 공통 hardening(UMask 0077·NoNewPrivileges·PrivateTmp·ProtectSystem full·cgroup kill)을 갖는다";
      cond = pjHardeningOk pjTemplate && pjHardeningOk pjSync;
    }
    {
      name = "Test PJ2: RestrictNamespaces는 의도적으로 미적용 (하위 도구의 user namespace 요구 — 켜려면 이 테스트와 함께 재결정)";
      cond = pjNoNamespaceRestriction;
    }
    {
      name = "Test PJ3: bounded timeout — template 8h, sync 5min";
      cond = pjBoundedTimeout;
    }
    {
      name = "Test PJ4: sync timer가 timers.target에 걸리고 부팅 2분 + 15분 간격으로 돈다";
      cond =
        pjSyncTimer.wantedBy == [ "timers.target" ]
        && pjSyncTimer.timerConfig.OnBootSec == "2min"
        && pjSyncTimer.timerConfig.OnUnitActiveSec == "15min";
    }
    {
      name = "Test PJ5: linger 활성 — 로그인 세션 없이 user manager가 부팅부터 상주해야 무인 스케줄이 성립";
      cond = pjLingerOn;
    }
    {
      # 근거는 codex-remote-control.nix의 PrivateTmp 주석 — 살아남는 데몬(KillMode=process)의
      # /tmp 소켓이 private /tmp와 함께 지워지는 조합을 막는다.
      name = "Test CRC1: codex-remote-control-ensure는 데몬이 호스트 /tmp에 소켓을 두도록 PrivateTmp를 쓰지 않는다";
      cond =
        let
          svc = nixosCfg.systemd.services.codex-remote-control-ensure.serviceConfig;
        in
        svc.KillMode == "process" && !(svc.PrivateTmp or false);
    }
    {
      name = "Test CRC2: Desktop SSH는 별도 app-server를 생성하지 않고 관리형 서버를 사용한다";
      cond = nixosCfg.environment.variables.CODEX_SSH_SKIP_APP_SERVER_BOOT == "true";
    }
    {
      name = "Test CRC3: 같은 Codex 장애의 재알림은 점검 주기보다 길어야 한다";
      cond =
        nixosCfg.systemd.services.codex-remote-control-ensure.environment.ALERT_REPEAT_SECONDS == "21600";
    }
    {
      name = "Test D28a: C 정책의 persistent additional working roots는 exact Workspace-only여야 함";
      cond = claudeSettings.permissions.additionalDirectories == expectedClaudeAdditionalDirectories;
    }
    {
      name = "Test D28b: on-demand CLAUDE.md auto-load flag는 유지하되 deadline/TCC 성공 증거가 아님";
      cond = claudeSettings.env.CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD == "1";
    }
    {
      # #1422: 커밋 트레일러·PR 본문에 세션 링크 등 attribution을 붙이는 기본 동작을 끈다.
      # 93dad04a에서 deprecated된 includeCoAuthoredBy를 지우고 `attribution: false` 전체형으로 바꿨다.
      # #1422가 전체형을 피한 근거(v2.1.281 미만은 settings 파일 전체를 건너뜀)는 설치 버전이 그
      # 이상이면 해당하지 않는다 (2026-11 Mac 2.1.318 확인, 재확인: 각 호스트에서 `claude --version`).
      name = "Test D28c: Claude attribution은 attribution=false 전체형으로 꺼져 있고 includeCoAuthoredBy는 없어야 함";
      cond = (claudeSettings.attribution or null) == false && !(claudeSettings ? includeCoAuthoredBy);
    }
    {
      name = "Test D31: Claude RC의 플랫폼별 flock selector가 exact 구현을 반환해야 함";
      cond = claudeRcLinuxFlock == "util-linux" && claudeRcDarwinFlock == "discoteq-flock";
    }
    {
      name = "Test D32: NixOS Claude RC ensure는 unattended automatic drift policy를 유지해야 함";
      cond =
        nixosCfg.homeserver.claudeRemoteControl.enable
        && nixosCfg.systemd.services.claude-rc-ensure.environment.CLAUDE_RC_DRIFT_POLICY == "automatic";
    }
    {
      # linux(MiniPC)는 XDG_RUNTIME_DIR(systemd tmpfs, dirhelper 없음) — darwin 전용
      # 영속 배치 override(darwin 리스트의 D34)가 linux로 새지 않고 upstream 기본값을
      # 유지해야 한다. HM 사용자는 기존 let 바인딩 nixosHm(constants.username
      # 고정)을 재사용한다.
      name = "Test D33: NixOS HM agenix secretsDir는 XDG_RUNTIME_DIR 기본값을 유지해야 함";
      cond =
        nixpkgsLib.hasInfix "XDG_RUNTIME_DIR" nixosHm.age.secretsDir
        && nixpkgsLib.hasInfix "XDG_RUNTIME_DIR" nixosHm.age.secretsMountPoint;
    }
    # ── headless Anki (#1306) ──
    {
      name = "Test AH1: homeserver.ankiHost가 lab·main 두 인스턴스를 켜고, 4개 포트가 서로 다르며 다른 homeserver 포트와 겹치지 않아야 함";
      cond =
        ankiHostCfg.enable
        && (ankiHostCfg.instances ? lab)
        && (ankiHostCfg.instances ? main)
        && ankiHostPortsUnique
        && ankiHostPortsDisjointFromHomeserver;
    }
    {
      name = "Test AH2: 인스턴스 포트가 constants 단일 소스와 일치해야 함 (lab ${toString constants.network.ports.ankiConnectLab}/${toString constants.network.ports.ankiHelperLab}, main ${toString constants.network.ports.ankiConnectMain}/${toString constants.network.ports.ankiHelperMain})";
      cond =
        ankiHostCfg.instances.lab.port == constants.network.ports.ankiConnectLab
        && ankiHostCfg.instances.lab.helperPort == constants.network.ports.ankiHelperLab
        && ankiHostCfg.instances.main.port == constants.network.ports.ankiConnectMain
        && ankiHostCfg.instances.main.helperPort == constants.network.ports.ankiHelperMain;
    }
    {
      name = "Test AH2a: Linux Anki 런타임 검사가 CI와 시스템 빌드에 동일하게 연결되고 Darwin 검사에는 노출되지 않아야 함";
      cond =
        builtins.elem ankiRuntimeCheck.drvPath (map (check: check.drvPath) nixosCfg.system.checks)
        && builtins.elem ankiRuntimeCheck.outPath (
          nixpkgsLib.splitString " " nixosCfg.system.build.toplevel.passedChecks
        )
        && !((flake.checks.aarch64-darwin or { }) ? anki-host-runtime);
    }
    {
      name = "Test AH2b: 저장소 SHA만 바뀌면 Anki main 유닛은 동일하고 신규 SHA 환경 변수는 없어야 함 (#1502)";
      cond =
        !(ankiHostMain.environment ? ANKI_HOST_MANAGED_SOURCE_REV)
        && ankiHostMainUnit nixosCfg == ankiHostMainUnit ankiHostRevisionOnly
        &&
          nixosCfg.systemd.units."anki-host-main.service".text
          == ankiHostRevisionOnly.systemd.units."anki-host-main.service".text;
    }
    {
      name = "Test AH2c: Anki·helper·bundle 패키지 식별자 변경은 각각 main 유닛에 반영되고 기본 재시작 정책을 유지해야 함 (#1502, 평가만)";
      cond =
        ankiHostMain.restartIfChanged
        && builtins.all (unit: unit != ankiHostMainUnit nixosCfg) [
          ankiHostPackageChangedUnit
          ankiHostHelperChangedUnit
          ankiHostBundleChangedUnit
        ];
    }
    {
      name = "Test AH3: AnkiConnect·헬퍼가 127.0.0.1에만 바인딩되고 인스턴스가 offscreen Qt로 뜨며, single-instance 키가 인스턴스별로 달라야 함 (같은 유저의 두 anki가 서로 명령을 넘기는 사고 방지)";
      cond =
        ankiHostLoopbackSourcePinned
        && ankiHostRunsOffscreen ankiHostLab
        && ankiHostRunsOffscreen ankiHostMain
        &&
          ankiHostLab.environment.ANKI_SINGLE_INSTANCE_KEY
          != ankiHostMain.environment.ANKI_SINGLE_INSTANCE_KEY
        && ankiHostLab.environment.ANKI_HOST_HELPER_PORT != ankiHostMain.environment.ANKI_HOST_HELPER_PORT;
    }
    {
      name = "Test AH4: 인스턴스 유닛 하드닝 (NoNewPrivileges/PrivateTmp/ProtectSystem=strict/ProtectHome/전용 유저/MemoryMax=1G) + multi-user.target 배선";
      cond =
        ankiHostHardeningOk ankiHostLab
        && ankiHostHardeningOk ankiHostMain
        && ankiHostLab.wantedBy == [ "multi-user.target" ]
        && ankiHostMain.wantedBy == [ "multi-user.target" ];
    }
    {
      name = "Test AH5: AnkiWeb 자격은 main 인스턴스에만 주입되고(lab은 로그인 없음) 시크릿은 서비스 유저 소유 0400이어야 하며, 컬렉션 교체(/import-colpkg)는 allowImport 옵션으로 lab에만 열리고, sync ≤ 1 인스턴스·allowImport↔sync.enable 배타 두 assertion이 선언돼야 함";
      cond =
        (ankiHostMain.environment ? ANKI_HOST_SYNC_CREDENTIALS)
        && !(ankiHostLab.environment ? ANKI_HOST_SYNC_CREDENTIALS)
        && ankiHostCfg.instances.lab.allowImport
        && !ankiHostCfg.instances.main.allowImport
        && ankiHostLab.environment.ANKI_HOST_ALLOW_IMPORT == "1"
        && !(ankiHostMain.environment ? ANKI_HOST_ALLOW_IMPORT)
        && ankiHostImportExclusionAssertion
        && ankiHostSingleAccountAssertion
        && nixosCfg.age.secrets.anki-ankiweb.owner == constants.ankiHost.user
        && nixosCfg.age.secrets.anki-ankiweb.mode == "0400"
        && nixosCfg.age.secrets.pushover-anki.owner == "root"
        && nixosCfg.age.secrets.pushover-anki.mode == "0400";
    }
    {
      name = "Test AH6: sync 타이머는 main만 존재하고(lab은 sync 비활성) 부팅 3분 + ${ankiHostCfg.instances.main.sync.interval} 간격(monotonic — Persistent 없음)이며, 서비스는 Pushover를 LoadCredential로만 받고 시크릿 부재 시 ConditionPathExists로 건너뛰어야 함";
      cond =
        !(nixosCfg.systemd.timers ? "anki-host-sync-lab")
        && ankiHostSyncMainTimer.wantedBy == [ "timers.target" ]
        && ankiHostSyncMainTimer.timerConfig.OnBootSec == "3min"
        && ankiHostSyncMainTimer.timerConfig.OnUnitActiveSec == ankiHostCfg.instances.main.sync.interval
        && !(ankiHostSyncMainTimer.timerConfig ? Persistent)
        && builtins.any (
          c: nixpkgsLib.hasPrefix "pushover:" c
        ) ankiHostSyncMain.serviceConfig.LoadCredential
        && ankiHostSyncMain.serviceConfig.User == constants.ankiHost.user
        && ankiHostSyncMain.unitConfig.ConditionPathExists == nixosCfg.age.secrets.pushover-anki.path;
    }
    {
      name = "Test AH6-2: 부트스트랩 유닛(anki-host-sync-main-bootstrap)은 존재하되 어떤 target에도 걸리지 않고(수동 1회 실행), allow-download-if-empty 모드로만 호출해야 함 (빈 컬렉션 첫 다운로드 — 자동 방향 결정 금지)";
      cond =
        ankiHostSyncMainBootstrap.wantedBy == [ ]
        && !(nixosCfg.systemd.timers ? "anki-host-sync-main-bootstrap")
        && nixpkgsLib.hasSuffix " --mode allow-download-if-empty" ankiHostSyncMainBootstrap.serviceConfig.ExecStart
        && !(nixpkgsLib.hasInfix "--mode" ankiHostSyncMain.serviceConfig.ExecStart)
        && ankiHostSyncMainBootstrap.serviceConfig.User == constants.ankiHost.user;
    }
    {
      name = "Test AH7: 백업 타이머가 timers.target에 걸리고 OnCalendar가 옵션(${ankiHostCfg.backupTime})과 같으며, 백업 서비스는 strict + HDD/상태 디렉터리만 쓰기 가능하고, 검증용 lab은 백업 대상에서 빠져야 함 (INSTANCES: ${ankiHostBackup.environment.INSTANCES})";
      cond =
        ankiHostBackupTimer.wantedBy == [ "timers.target" ]
        && ankiHostBackupTimer.timerConfig.OnCalendar == ankiHostCfg.backupTime
        && ankiHostBackupTimer.timerConfig.Persistent == true
        && ankiHostBackup.serviceConfig.ProtectSystem == "strict"
        && builtins.elem "${constants.paths.mediaData}/${constants.paths.ankiHostBackupsRelPath}" ankiHostBackup.serviceConfig.ReadWritePaths
        && ankiHostBackup.unitConfig.ConditionPathExists == nixosCfg.age.secrets.pushover-anki.path
        # 쓰기 경로는 HDD 백업 디렉터리 + 백업 대상 인스턴스의 backups/뿐 — 살아 있는 프로필·상태 루트 전체는 열지 않는다
        && builtins.elem "${constants.paths.ankiHostState}/main/backups" ankiHostBackup.serviceConfig.ReadWritePaths
        && !(builtins.elem constants.paths.ankiHostState ankiHostBackup.serviceConfig.ReadWritePaths)
        && !(builtins.elem "${constants.paths.ankiHostState}/lab/backups" ankiHostBackup.serviceConfig.ReadWritePaths)
        && !ankiHostCfg.instances.lab.backup.enable
        && ankiHostBackup.environment.INSTANCES == "main:${toString ankiHostCfg.instances.main.helperPort}";
    }
    {
      name = "Test AH8a: 타임아웃 사다리(애드온 락 ${toString constants.ankiHost.helperBusyWaitSecs}s + 메인 ${toString constants.ankiHost.helperMainTimeoutSecs}s < curl ${toString constants.ankiHost.helperCurlMaxTimeSecs}s)가 성립하고 애드온·sync 스크립트 상수 env가 constants와 일치해야 함";
      cond = ankiHostLadderOk;
    }
    {
      name = "Test AH8b: 유닛 예산이 스크립트 최악 실행 시간 이상이어야 함 (sync ${ankiHostSyncMain.serviceConfig.TimeoutStartSec} ≥ ${toString ankiHostSyncWorstSecs}s, backup ${ankiHostBackup.serviceConfig.TimeoutStartSec} ≥ ${toString ankiHostBackupWorstSecs}s)";
      cond = ankiHostBudgetOk;
    }
    {
      name = "Test AH8c: 공용 헬퍼 env가 sync·backup 유닛에 같은 값으로 주입되고, 스크립트 소스의 `\${VAR:?}` 요구 집합(helper-call ${toString (builtins.length ankiHostHelperCallRequired)}·sync ${toString (builtins.length ankiHostSyncScriptRequired)}·backup ${toString (builtins.length ankiHostBackupScriptRequired)}개)을 유닛 env가 전부 덮어야 함";
      cond = ankiHostEnvSetsOk;
    }
    {
      name = "Test AM1: MCP 서비스는 anki-host와 다른 전용 유저(${constants.ankiMcp.user})로 돌고 anki-host 그룹에만 속하며(상태 사본 읽기), strict 하드닝 + 0700 상태 디렉터리여야 함";
      cond =
        ankiMcpCfg.enable
        && ankiMcpSvc.serviceConfig.User == constants.ankiMcp.user
        && constants.ankiMcp.user != constants.ankiHost.user
        && nixosCfg.users.users.${constants.ankiMcp.user}.extraGroups == [ constants.ankiHost.user ]
        && ankiMcpSvc.serviceConfig.ProtectSystem == "strict"
        && ankiMcpSvc.serviceConfig.NoNewPrivileges == true
        && ankiMcpSvc.serviceConfig.StateDirectoryMode == "0700";
    }
    {
      name = "Test AM2: MCP·승인 앱은 loopback 포트(${toString constants.network.ports.ankiMcp}/${toString constants.network.ports.ankiMcpApproval})에만 바인딩(소스 핀)하고, issuer·승인 URL·AnkiConnect·헬퍼·sync 유닛·상태 사본 경로가 constants에서 파생돼야 함";
      cond =
        ankiMcpSvc.environment.ANKI_MCP_PORT == toString constants.network.ports.ankiMcp
        && ankiMcpSvc.environment.ANKI_MCP_APPROVAL_PORT == toString constants.network.ports.ankiMcpApproval
        && ankiMcpSvc.environment.ANKI_MCP_PUBLIC_URL == "https://${constants.ankiMcp.publicHostname}"
        && ankiMcpSvc.environment.ANKI_MCP_APPROVAL_URL == "https://${ankiMcpFqdn}:${ankiMcpApprovalPublic}"
        &&
          ankiMcpSvc.environment.ANKI_CONNECT_URL
          == "http://127.0.0.1:${toString ankiHostCfg.instances.main.port}"
        &&
          ankiMcpSvc.environment.ANKI_HELPER_URL
          == "http://127.0.0.1:${toString ankiHostCfg.instances.main.helperPort}"
        && ankiMcpSvc.environment.ANKI_SYNC_UNIT == "anki-host-sync-main.service"
        && ankiMcpSvc.environment.ANKI_SYNC_STATUS_FILE == "${constants.paths.ankiHostStatusRun}/main.json"
        && nixpkgsLib.hasInfix "host=\"127.0.0.1\"" ankiMcpServerSrc
        # 두 uvicorn 서버가 각각 loopback에 바인딩 — 한쪽 문자열만으로 통과하지 않게 둘 다 본다
        && nixpkgsLib.hasInfix "uvicorn.Config(funnel_app, host=\"127.0.0.1\"" ankiMcpServerSrc
        && nixpkgsLib.hasInfix "uvicorn.Config(approval_app, host=\"127.0.0.1\"" ankiMcpServerSrc
        && nixpkgsLib.hasInfix "allowed_hosts=[public_host" ankiMcpServerSrc;
    }
    {
      name = "Test AM3: Cloudflare 단일 hostname은 MCP loopback만 공개하고, credential은 root0400·LoadCredential이어야 하며, 승인9443은 tailnet 전용이고 Caddy443·미리보기를 보존해야 함";
      cond =
        nixosCfg.services.cloudflared.enable
        && builtins.attrNames ankiMcpTunnel.ingress == [ constants.ankiMcp.publicHostname ]
        &&
          ankiMcpTunnel.ingress.${constants.ankiMcp.publicHostname}
          == "http://127.0.0.1:${toString ankiMcpCfg.port}"
        && ankiMcpTunnel.default == "http_status:404"
        && ankiMcpTunnel.credentialsFile == nixosCfg.age.secrets.anki-mcp-cloudflared.path
        && nixosCfg.age.secrets.anki-mcp-cloudflared.owner == "root"
        && nixosCfg.age.secrets.anki-mcp-cloudflared.mode == "0400"
        &&
          ankiMcpTunnelSvc.serviceConfig.LoadCredential
          == [ "credentials.json:${nixosCfg.age.secrets.anki-mcp-cloudflared.path}" ]
        && ankiMcpTunnelSvc.serviceConfig.DynamicUser
        && nixosCfg.services.cloudflared.certificateFile == null
        && ankiMcpTunnel.certificateFile == null
        && builtins.elem "anki-mcp-tailscale.service" ankiMcpTunnelSvc.requires
        && builtins.elem "anki-mcp-tailscale.service" ankiMcpTunnelSvc.after
        && constants.network.ports.ankiMcpLegacyFunnel == 8443
        && !(builtins.elem constants.network.ports.ankiMcpApprovalPublic [
          443
          8443
          10000
        ])
        && !(nixpkgsLib.hasInfix "--https=443" ankiMcpModuleSrc)
        && nixpkgsLib.hasInfix ".TCP[\"443\"] == null" ankiMcpModuleSrc
        && !(nixpkgsLib.hasInfix "tailscale funnel --bg" ankiMcpModuleSrc)
        && nixpkgsLib.hasInfix "all((.AllowFunnel // {}) | to_entries[]; .value != true)" ankiMcpModuleSrc
        && nixpkgsLib.hasInfix "tailscale serve --bg --https=\${toString approvalPublicPort}" ankiMcpModuleSrc
        && nixpkgsLib.hasInfix ".AllowFunnel[$approval] == true" ankiMcpModuleSrc
        && nixpkgsLib.hasInfix "tailscale serve --https=\${toString approvalPublicPort} off" ankiMcpModuleSrc
        && nixpkgsLib.hasInfix "tailscale serve --https=\${toString legacyFunnelPort} off" ankiMcpModuleSrc
        && builtins.isString ankiMcpWire.serviceConfig.ExecStop
        && ankiMcpWire.wantedBy == [ "multi-user.target" ]
        && ankiMcpWire.serviceConfig.Type == "oneshot"
        && nixpkgsLib.hasInfix "timeout \${toString cmdTimeoutSecs} tailscale serve --bg" ankiMcpModuleSrc
        && builtins.isInt ankiMcpWire.serviceConfig.TimeoutStartSec
        && ankiMcpWire.serviceConfig.TimeoutStartSec > constants.ankiMcp.tailscaleCmdTimeoutSecs * 2
        && nixpkgsLib.hasInfix "http://127.0.0.1:${toString ankiMcpCfg.port}/.well-known/oauth-authorization-server" smokeSvc.environment.LOOPBACK_ENDPOINT_LIST
        && !(nixpkgsLib.hasInfix constants.ankiMcp.publicHostname smokeSvc.environment.ENDPOINT_LIST)
        && nixpkgsLib.hasInfix "200|https://${constants.ankiMcp.publicHostname}/.well-known/oauth-authorization-server" smokeSvc.environment.PUBLIC_ENDPOINT_LIST
        && smokeSvc.environment.APPROVAL_FQDN == ankiMcpFqdn
        && smokeSvc.environment.LEGACY_FUNNEL_PORT == ankiMcpLegacyFunnel
        && smokeSvc.environment.APPROVAL_PORT == ankiMcpApprovalPublic
        && smokeSvc.environment.APPROVAL_TARGET == "http://127.0.0.1:${toString ankiMcpCfg.approvalPort}";
    }
    {
      name = "Test AM6: ts-serve(dev 미리보기)는 Caddy·MCP·승인과 별개의 HTTPS 포트(${toString constants.network.ports.tailscaleDevPreviewHttps})만 만지고, 노드 전체 serve config를 지우는 reset은 helper에 없어야 함";
      cond =
        constants.network.ports.tailscaleDevPreviewHttps != 443
        && constants.network.ports.tailscaleDevPreviewHttps != constants.network.ports.ankiMcpLegacyFunnel
        && constants.network.ports.tailscaleDevPreviewHttps != constants.network.ports.ankiMcpApprovalPublic
        && nixpkgsLib.hasInfix "https_port=\${previewPort}" tsServeSrc
        && nixpkgsLib.hasInfix "serve --bg --https=\"$https_port\"" tsServeSrc
        && nixpkgsLib.hasInfix "serve --https=\"$https_port\" off" tsServeSrc
        && !(nixpkgsLib.hasInfix "\"$ts\" serve reset" tsServeSrc)
        && !(nixpkgsLib.hasInfix "serve --bg \"$port\"" tsServeSrc)
        # MCP 서비스는 등록 상한·본문 상한을 constants에서 받아야 함 (인증 없는 /register 방어)
        &&
          ankiMcpSvc.environment.ANKI_MCP_REG_MAX_CLIENTS == toString constants.ankiMcp.registrationMaxClients
        && ankiMcpSvc.environment.ANKI_MCP_MAX_BODY_BYTES == toString constants.ankiMcp.maxRequestBodyBytes
        &&
          ankiMcpSvc.environment.ANKI_MCP_BODY_READ_TIMEOUT_SECS
          == toString constants.ankiMcp.bodyReadTimeoutSecs
        &&
          ankiMcpSvc.environment.ANKI_MCP_MAX_CONCURRENCY == toString constants.ankiMcp.maxConcurrentRequests
        && ankiMcpSvc.environment.ANKI_MCP_REG_BURST == toString constants.ankiMcp.registrationBurst
        # 업로드 위젯의 입장권 수명·본문 기한도 constants에서 받아야 함
        &&
          ankiMcpSvc.environment.ANKI_MCP_UPLOAD_TICKET_TTL_SECS
          == toString constants.ankiMcp.uploadTicketTtlSecs
        &&
          ankiMcpSvc.environment.ANKI_MCP_UPLOAD_READ_TIMEOUT_SECS
          == toString constants.ankiMcp.uploadReadTimeoutSecs;
    }
    {
      name = "Test AM4: sync 트리거는 polkit 규칙으로 anki-mcp 유저에게 anki-host-sync-main.service의 start만 허용하고, 승인 문구 시크릿은 root 0400 + LoadCredential로만 전달돼야 함";
      cond =
        nixosCfg.security.polkit.enable
        && nixpkgsLib.hasInfix "anki-host-sync-main.service" nixosCfg.security.polkit.extraConfig
        && nixpkgsLib.hasInfix "action.lookup(\"verb\") == \"start\"" nixosCfg.security.polkit.extraConfig
        && nixpkgsLib.hasInfix "subject.user == \"${constants.ankiMcp.user}\"" nixosCfg.security.polkit.extraConfig
        # 규칙 단위: 한 addRule 안에서 unit·verb=start·user가 AND로 묶여 있고 다른 verb는 없어야 함
        && nixpkgsLib.hasInfix ''
          action.lookup("unit") == "''${syncUnit}" &&
                      action.lookup("verb") == "start" &&
                      subject.user == "''${user}") {
                    return polkit.Result.YES;'' ankiMcpModuleSrc
        && !(nixpkgsLib.hasInfix "\"stop\"" nixosCfg.security.polkit.extraConfig)
        && !(nixpkgsLib.hasInfix "\"restart\"" nixosCfg.security.polkit.extraConfig)
        && nixosCfg.age.secrets.anki-mcp-oauth.owner == "root"
        && nixosCfg.age.secrets.anki-mcp-oauth.mode == "0400"
        &&
          ankiMcpSvc.serviceConfig.LoadCredential == [
            "approval:${nixosCfg.age.secrets.anki-mcp-oauth.path}"
            "read:${constants.paths.ankiHostCredentials}/main/read"
            "operation:${constants.paths.ankiHostCredentials}/main/operation"
            "pushover:${nixosCfg.age.secrets.pushover-anki.path}"
          ];
    }
    {
      name = "Test AH9: local role keys are runtime credentials; every consumer waits for key generation and MCP cannot obtain maintenance/schema keys";
      cond =
        builtins.all
          (
            name:
            let
              svc = nixosCfg.systemd.services."anki-host-${name}";
            in
            builtins.elem "anki-host-keys-${name}.service" svc.requires
            &&
              svc.serviceConfig.LoadCredential
              == (map (role: "${role}:${constants.paths.ankiHostCredentials}/${name}/${role}") [
                "read"
                "operation"
                "maintenance"
                "schema"
              ])
              ++
                nixpkgsLib.optional ankiHostCfg.instances.${name}.sync.enable
                  "pushover:${nixosCfg.age.secrets.pushover-anki.path}"
            && (svc.environment ? ANKI_HOST_MANAGED_BUNDLE) == ankiHostCfg.instances.${name}.sync.enable
            &&
              (builtins.any (
                package: (package.name or "") == "anki-host-managed-${name}"
              ) nixosCfg.environment.systemPackages) == (svc.environment ? ANKI_HOST_MANAGED_BUNDLE)
            && builtins.any (
              package: (package.name or "") == "anki-host-unused-tags-${name}"
            ) nixosCfg.environment.systemPackages
          )
          [
            "main"
            "lab"
          ]
        && builtins.elem "maintenance:${constants.paths.ankiHostCredentials}/main/maintenance" ankiHostSyncMain.serviceConfig.LoadCredential
        &&
          ankiHostSyncMainBootstrap.serviceConfig.LoadCredential
          == ankiHostSyncMain.serviceConfig.LoadCredential
        && builtins.elem "maintenance-main:${constants.paths.ankiHostCredentials}/main/maintenance" ankiHostBackup.serviceConfig.LoadCredential
        && builtins.elem "anki-host-keys-main.service" ankiHostSyncMain.requires
        && builtins.elem "anki-host-keys-main.service" ankiHostBackup.requires
        && builtins.elem "anki-host-keys-main.service" ankiMcpSvc.requires
        && !(builtins.any (
          value: nixpkgsLib.hasPrefix "schema:" value || nixpkgsLib.hasPrefix "maintenance:" value
        ) ankiMcpSvc.serviceConfig.LoadCredential);
    }
    {
      name = "Test AH10: schema execution is root-only, restore points have a narrow mirror unit, and status ownership stays anki-host";
      cond =
        let
          schema = nixosCfg.systemd.services."anki-host-schema-main@";
          mirror = nixosCfg.systemd.services."anki-host-mirror-main@";
        in
        schema.serviceConfig.User == "root"
        && schema.wantedBy == [ ]
        && schema.environment.HELPER_CREDENTIAL_FILE == "%d/schema"
        &&
          schema.serviceConfig.LoadCredential == [
            "pushover:${nixosCfg.age.secrets.pushover-anki.path}"
            "schema:${constants.paths.ankiHostCredentials}/main/schema"
          ]
        && schema.environment.STATE_OWNER == constants.ankiHost.user
        && schema.environment.STATE_GROUP == constants.ankiHost.user
        &&
          mirror.serviceConfig.ReadWritePaths == [
            "${constants.paths.ankiHostState}/main/restore-points"
            "${constants.paths.mediaData}/${constants.paths.ankiHostRestorePointsRelPath}"
          ]
        && builtins.elem "d ${constants.paths.ankiHostCredentials} 0700 root root -" nixosCfg.systemd.tmpfiles.rules
        && constants.ankiHost.mirrorTimeoutSecs < constants.ankiHost.helperMainTimeoutSecs;
    }
    {
      name = "Test AM5: sync 유닛은 상태 사본 게시판(${constants.paths.ankiHostStatusRun})을 env로 받고 쓰기 가능하며, 게시판은 anki-host 0750 tmpfiles로 만들어지고 MCP의 상태 파일 경로가 그 아래여야 함";
      cond =
        ankiHostSyncMain.environment.STATUS_RUN_DIR == constants.paths.ankiHostStatusRun
        && builtins.elem constants.paths.ankiHostStatusRun ankiHostSyncMain.serviceConfig.ReadWritePaths
        && builtins.elem "d ${constants.paths.ankiHostStatusRun} 0750 ${constants.ankiHost.user} ${constants.ankiHost.user} -" nixosCfg.systemd.tmpfiles.rules
        && nixpkgsLib.hasPrefix "${constants.paths.ankiHostStatusRun}/" ankiMcpSvc.environment.ANKI_SYNC_STATUS_FILE;
    }
    {
      # #1367: find -mtime +"$RETENTION_DAYS"로 정리하는 백업이므로 음수는 방금 만든 백업까지 지우는 위험한 값.
      name = "Test BR1: homeserver.immichBackup.retentionDays에 음수를 넣으면 평가가 실패해야 함";
      cond = !(retentionDaysEval [ "homeserver" "immichBackup" "retentionDays" ] (-1)).success;
    }
    {
      # 0 = find -mtime +0으로 24시간 넘은 백업을 지우고 당일 백업만 남기는 설정으로 허용.
      name = "Test BR2: homeserver.immichBackup.retentionDays에 0을 넣으면 평가를 통과해야 함";
      cond =
        (retentionDaysEval [ "homeserver" "immichBackup" "retentionDays" ] 0) == {
          success = true;
          value = 0;
        };
    }
    {
      name = "Test BR3: homeserver.karakeepBackup.retentionDays에 음수를 넣으면 평가가 실패해야 함";
      cond = !(retentionDaysEval [ "homeserver" "karakeepBackup" "retentionDays" ] (-1)).success;
    }
    {
      name = "Test BR4: homeserver.karakeepBackup.retentionDays에 0을 넣으면 평가를 통과해야 함";
      cond =
        (retentionDaysEval [ "homeserver" "karakeepBackup" "retentionDays" ] 0) == {
          success = true;
          value = 0;
        };
    }
    {
      # #1369: nofail HDD가 미마운트여도 부팅은 계속되므로, 백업 실행 자체를 systemd가
      # 막아야 한다 — mediaData가 일반 디렉터리로 존재하면 이 유닛이 시작하지 않아야 함.
      name = "Test MG1: immich-db-backup은 대상 HDD(mediaData) 마운트를 RequiresMountsFor로 요구해야 함";
      cond = builtins.elem constants.paths.mediaData (immichDbBackup.unitConfig.RequiresMountsFor or [ ]);
    }
    {
      name = "Test MG2: immich-originals-mirror은 대상 HDD(mediaData) 마운트를 RequiresMountsFor로 요구해야 함";
      cond = builtins.elem constants.paths.mediaData (
        immichOriginalsMirror.unitConfig.RequiresMountsFor or [ ]
      );
    }
    {
      name = "Test MG3: anki-host-backup은 대상 HDD(mediaData) 마운트를 RequiresMountsFor로 요구해야 함";
      cond = builtins.elem constants.paths.mediaData (ankiHostBackup.unitConfig.RequiresMountsFor or [ ]);
    }
    {
      name = "Test MG3b: karakeep-backup은 대상 HDD(mediaData) 마운트를 RequiresMountsFor로 요구해야 함";
      cond = builtins.elem constants.paths.mediaData (karakeepBackup.unitConfig.RequiresMountsFor or [ ]);
    }
    {
      name = "Test MG3c: 활성 Copyparty는 쓰기 볼륨의 HDD(mediaData) 마운트를 요구해야 함";
      cond =
        nixosCfg.homeserver.copyparty.enable
        && builtins.elem constants.paths.mediaData (copypartyService.unitConfig.RequiresMountsFor or [ ])
        && builtins.elem "${constants.paths.mediaData}:/data" containers.copyparty.volumes;
    }
    {
      name = "Test MG3d: Copyparty 비활성 구성에는 컨테이너·설정 생성 유닛이 없어야 함";
      cond =
        !(copypartyDisabledCfg.virtualisation.oci-containers.containers ? copyparty)
        && !(copypartyDisabledCfg.systemd.services ? podman-copyparty)
        && !(copypartyDisabledCfg.systemd.services ? copyparty-config);
    }
    {
      name = "Test MG3e: Copyparty 인증 조건·설정 생성 순서·두 입력의 재시작 트리거를 유지해야 함";
      cond =
        copypartyService.unitConfig.ConditionPathExists == nixosCfg.age.secrets.copyparty-password.path
        && builtins.elem "podman-copyparty.service" copypartyConfigService.wantedBy
        && builtins.elem "podman-copyparty.service" copypartyConfigService.before
        && builtins.elem (toString copypartyConfigService.serviceConfig.ExecStart) (
          map toString copypartyService.restartTriggers
        )
        && builtins.elem "${nixosCfg.age.secrets.copyparty-password.file}" (
          map toString copypartyService.restartTriggers
        )
        && builtins.elem "${nixosCfg.age.secrets.copyparty-password.file}" (
          map toString copypartyConfigService.restartTriggers
        );
    }
    {
      # 리뷰: MOUNT_ROOT가 실제 mediaData와 다른 값으로 새거나(오타 등) mediaData 자체가
      # fileSystems에 등록되지 않은 상태로 갈라지지 않도록, 스크립트를 직접 실행하는 두 유닛의
      # MOUNT_ROOT가 fileSystems 키 집합에 실제로 있는지 확인한다.
      name = "Test MG4: immich-db-backup·immich-originals-mirror의 MOUNT_ROOT가 nixosCfg.fileSystems에 등록된 마운트 지점이어야 함";
      cond =
        immichDbBackup.environment.MOUNT_ROOT == constants.paths.mediaData
        && immichOriginalsMirror.environment.MOUNT_ROOT == constants.paths.mediaData
        && builtins.elem constants.paths.mediaData (builtins.attrNames nixosCfg.fileSystems);
    }
    {
      # 완료 조건 "nofail 부팅 정책을 유지한다" — mediaData 파일시스템 옵션에 nofail이 있어야
      # 이 이슈의 마운트 가드가 부팅 실패를 유발하지 않는다는 전제가 성립한다.
      name = "Test MG5: fileSystems.\${mediaData}.options에 nofail이 있어야 함(부팅 정책 유지)";
      cond = builtins.elem "nofail" nixosCfg.fileSystems.${constants.paths.mediaData}.options;
    }
    {
      # #1387: 스모크 검사 본체를 files/로 추출하면서 백업 신선도 검사의 활성 조건과 대상이 유닛 환경
      # 변수로 옮겨졌다 — 판정은 위 smokeBackupWiringOk.
      name = "Test SM1: homeserver-smoke-test 백업 검사 환경이 백업 옵션과 백업 유닛의 BACKUP_DIR·INSTANCES를 따라야 함";
      cond = smokeBackupWiringOk nixosCfg;
    }
    {
      name = "Test SM2: immichBackup·anki 백업 인스턴스를 끄면 IMMICH_BACKUP_DIR·ANKI_BACKUP_INSTANCES는 빈 값이어야 함";
      cond =
        smokeBackupWiringOk smokeImmichAnkiOff
        && (smokeEnvOf smokeImmichAnkiOff).IMMICH_BACKUP_DIR == ""
        && (smokeEnvOf smokeImmichAnkiOff).ANKI_BACKUP_INSTANCES == "";
    }
    {
      name = "Test SM3: karakeepBackup·ankiHost를 끄면 KARAKEEP_BACKUP_DIR·ANKI_BACKUP_INSTANCES는 빈 값이어야 함";
      cond =
        smokeBackupWiringOk smokeKarakeepAnkiOff
        && (smokeEnvOf smokeKarakeepAnkiOff).KARAKEEP_BACKUP_DIR == ""
        && (smokeEnvOf smokeKarakeepAnkiOff).ANKI_BACKUP_INSTANCES == "";
    }
    {
      name = "Test SM4: 원본 미러의 성공 기록은 목적지 밖의 비공개 상태 디렉터리에 쓰고 스모크와 경로를 공유해야 함";
      cond =
        let
          stateName = constants.paths.immichOriginalsMirrorStateRelPath;
          stateDir = "/var/lib/${stateName}";
          env = immichOriginalsMirror.environment;
        in
        smokeMirrorWiringOk nixosCfg
        && immichOriginalsMirror.serviceConfig.StateDirectory == stateName
        && immichOriginalsMirror.serviceConfig.StateDirectoryMode == "0700"
        && builtins.elem stateDir immichOriginalsMirror.serviceConfig.ReadWritePaths
        && env.LAST_SUCCESS_FILE == "${stateDir}/last-success"
        && !(nixpkgsLib.hasPrefix "${env.DEST_DIR}/" env.LAST_SUCCESS_FILE)
        && !(nixpkgsLib.hasPrefix "${env.SRC_DIR}/" env.LAST_SUCCESS_FILE);
    }
    {
      name = "Test SM5: Immich 또는 원본 미러를 끄면 성공 기록 검사를 제외해야 함";
      cond =
        smokeMirrorWiringOk smokeImmichAnkiOff
        && smokeMirrorWiringOk smokeKarakeepAnkiOff
        && !(smokeImmichAnkiOff.systemd.services ? immich-originals-mirror)
        && !(smokeKarakeepAnkiOff.systemd.services ? immich-originals-mirror);
    }
    {
      name = "Test SM6: 원본 미러 타이머만 꺼도 실행 누락을 탐지할 성공 기록 검사를 유지해야 함";
      cond =
        smokeMirrorWiringOk smokeMirrorTimerOff
        && !smokeMirrorTimerOff.systemd.timers.immich-originals-mirror.enable
        &&
          (smokeEnvOf smokeMirrorTimerOff).IMMICH_ORIGINALS_LAST_SUCCESS_FILE == (smokeEnvOf nixosCfg)
          .IMMICH_ORIGINALS_LAST_SUCCESS_FILE;
    }
    {
      name = "Test KB1: karakeep-singlefile-bridge의 TimeoutStopSec(${toString karakeepSinglefileBridgeSvc.serviceConfig.TimeoutStopSec}s)이 브리지 소스의 drain 상한 기본값(${toString karakeepSinglefileBridgeDrainDefaultSec}s)보다 커야 함 — 짧으면 systemd가 정상 drain을 못 기다리고 SIGKILL로 끊는다";
      cond =
        karakeepSinglefileBridgeDrainDefaultSec != null
        &&
          karakeepSinglefileBridgeSvc.serviceConfig.TimeoutStopSec > karakeepSinglefileBridgeDrainDefaultSec;
    }
    {
      # 기본값 control-group에서는 stop 시 SIGTERM이 cgroup 전체로 가서, drain 중인
      # curl 자식(run_curl/send_pushover)까지 죽는다 — drain이 없는 것과 같아진다.
      name = "Test KB2: karakeep-singlefile-bridge의 KillMode가 mixed여야 함(SIGTERM이 메인에만 가야 drain 중 curl 자식이 살아남는다)";
      cond = karakeepSinglefileBridgeSvc.serviceConfig.KillMode == "mixed";
    }
  ]
  ++ tmuxVanillaTests "greenhead-minipc" true nixosHm
  ++ wtRetirementTests "greenhead-minipc" true nixosHm
  ++ neovimContractTests "greenhead-minipc" true nixosHm true
  ++ deltaContractTests "greenhead-minipc" true nixosHm
  ++ darwinIntentTests
  ++ [
    {
      name = "Rex: 개인 서버는 익명 TCP와 타인 계정을 허용하지 않아야 함";
      cond =
        nixosHm.services.rex.enable
        && !nixosHm.services.rex.allowAnonymous
        && nixosHm.services.rex.extraListen == [ ]
        && nixosHm.services.rex.tailscale.enable
        && !nixosHm.services.rex.tailscale.allowTailnetMembers
        && nixosHm.services.rex.tailscale.advertiseTags == [ ]
        && nixosHm.services.rex.tailscale.authKeyFile == null;
    }
    {
      name = "Rex: 로그아웃과 nrs가 실행 중인 개인 세션을 종료하지 않아야 함";
      cond =
        nixosCfg.users.users.greenhead.linger
        && nixosHm.systemd.user.services.rex.Unit.X-SwitchMethod == "keep-old"
        && nixosHm.systemd.user.services.rex.Service.Restart == "on-failure";
    }
    {
      name = "Rex: Mac 설정은 개인 호스트에만 적용하고 별도 서버 서비스를 만들지 않아야 함";
      cond = builtins.all (
        name:
        let
          home = builtins.head (builtins.attrValues darwinCfgs.${name}.config.home-manager.users);
          personal = builtins.elem name personalDarwinHosts;
        in
        home.programs.rex.enable == personal
        && !home.services.rex.enable
        && (home.xdg.configFile ? "rex/init.lua") == personal
      ) expectedDarwinHosts;
    }
    {
      name = "Desktop Anki add-ons are personal-only and do not enable the prefs/collection-owning Anki module";
      cond = builtins.all (
        name:
        let
          homes = darwinCfgs.${name}.config.home-manager.users;
          home = builtins.head (builtins.attrValues homes);
          enabled = builtins.elem name personalDarwinHosts;
        in
        home.programs.ankiAddons.enable == enabled
        && !home.programs.anki.enable
        && (home.home.activation ? ankiAddons) == enabled
        && builtins.length (builtins.attrNames home.programs.ankiAddons.addons) == 11
        && home.programs.ankiAddons.addons."24411424".config."reviewer delete note" == "<nop>"
        && home.programs.ankiAddons.addons."24411424".config."window_browser delete" == "<nop>"
        && home.programs.ankiAddons.addons."nixos-difficulty-badge".enabled
        && home.programs.ankiAddons.addons."nixos-difficulty-badge".package.source.name == "점검 후보"
        && !(home.programs.ankiAddons.addons."nixos-difficulty-badge".package.source ? url)
      ) expectedDarwinHosts;
    }
    (
      let
        version =
          host:
          (builtins.head (builtins.attrValues darwinCfgs.${host}.config.home-manager.users))
          .programs.ankiAddons.addons."2055492159".package.source.version;
      in
      {
        # 버전이 바뀌면 평가 단계에서 바로 알린다. 같은 버전의 패치·빌드 변경은 packages.nix의
        # fixed-output 해시가 새로 빌드하는 환경(CI)에서 실패시킨다.
        name = "Desktop AnkiConnect는 검토한 upstream 25.11.9.0 코드여야 함 — flake 갱신으로 바뀌면 새 코드를 검토한 뒤 이 검사를 갱신 (현재: ${builtins.concatStringsSep ", " (map version expectedDarwinHosts)})";
        cond = builtins.all (host: version host == "25.11.9.0") expectedDarwinHosts;
      }
    )
  ];

  # 모든 테스트를 순차적으로 평가 (실패 시 해당 테스트 이름과 함께 throw)
  runTests = builtins.foldl' (acc: t: if acc then check t.name t.cond true else acc) true tests;

in
runTests
