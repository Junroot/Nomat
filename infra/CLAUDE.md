# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

루트 `CLAUDE.md`도 함께 참조하세요.

## 구조

모든 서버 구성 요소는 **집에 있는 맥 미니 한 대**(Docker Desktop, 단일 노드 Swarm)에서 스택 두 개로 돈다.

```
app/          — 앱 스택 nomat-back (spring-app, nginx, cloudflared, alloy, node-exporter)
  compose.yml
  nginx.conf
  alloy-config.alloy
  deploy.sh          배포와 성공 판정
  ci-entrypoint.sh   CI 배포 키가 실행할 수 있는 유일한 명령
data/         — 데이터 스택 nomat-data (MySQL, ES, Redis)
  compose.yml
  elasticsearch.yml
  deploy.sh              사람이 실행하는 배포
  reindex-playlist.sh    MySQL → ES playlist-v2 다시 색인
backup/       — MySQL 일일 백업 (LaunchAgent → Cloudflare R2)
common.sh     — 서버 스크립트 공통 환경 (PATH, Docker 접속, .env 읽기)
.env.example  — 서버 ~/nomat/.env 의 키 목록
runbook/mac-mini.md — 초기 설정, 전환, 되돌리기, 복원, DB 접속, 재시작, 공개 주소 장애 절차
test/         — 스크립트·설정 테스트
grafana/      — Grafana Cloud 관측 자산 export 스냅샷 (UI가 원천, git은 스냅샷)
  dashboards/   spring-app·node-exporter·로그 대시보드 JSON
  alerting/     알림 규칙 그룹 export
  README.md     관측 자산 컨벤션 + 알림 카탈로그(규칙↔패널 미러링)
```

로그·메트릭은 Grafana Cloud로 보내고(아래 참조), 운영자는 Grafana UI에서 조회한다. 알림은 대시보드 패널을 미러링해 구성하며, 대시보드·알림 규칙은 `grafana/`에 export 스냅샷으로 버전 관리한다. 자세한 컨벤션·알림 카탈로그는 `grafana/README.md` 참조.

## 배포

- **앱 스택**: develop push → CI가 Tailscale로 사설망에 참여해 SSH 접속 → `ci-entrypoint.sh`가 서버 저장소를 `origin/develop`으로 맞추고 `deploy.sh` 실행
  - `back/**`: 커밋 SHA를 보내 그 이미지로 바꾼다
  - `infra/app/**`: 빈 값을 보내 **실행 중인 이미지 태그를 유지**하고 설정만 바꾼다
  - develop이 아닌 브랜치에서 수동 실행하면 `ping`만 보내 접속을 확인한다(백엔드는 이미지 빌드·푸시까지)
- **데이터 스택**: CI 자동 배포 없음. 서버에서 `infra/data/deploy.sh`를 직접 실행한다
- `docker stack deploy`는 자동 롤백이 일어나도 0을 반환한다. 배포 성공은 `deploy.sh`의 판정(이미지 태그, 태스크 상태, 모든 서비스의 갱신 상태와 실행 수, 공개 주소 `/info`의 응답)만 믿는다
- 공개 경로 서비스(spring-app, nginx, cloudflared)에는 `failure_action: rollback`을 유지한다. 기본값(pause)이면 갱신이 멈춘 뒤 다음 배포 때 옛 태스크가 내려가고 고장 난 버전만 남는다
- `cloudflared`의 헬스체크(`tunnel ready`)를 지우지 않는다. 토큰이 틀려도 프로세스는 떠 있으므로, 헬스체크가 없으면 갱신이 성공으로 끝나고 정상이던 태스크가 내려간다
- `nginx` 이미지는 버전과 digest를 함께 고정한다. 교체되면 WebSocket이 끊기므로 의도할 때만 올린다
- 이미지는 `linux/arm64`이고 커밋 SHA로만 태그한다. `latest`는 갱신하지도 쓰지도 않는다

## 핵심 설계

### 네트워크

**어떤 서비스에도 `ports:`를 쓰지 않는다.** Swarm은 `127.0.0.1:` 지정을 무시하고 모든 인터페이스에 포트를 연다. 공개 트래픽은 `cloudflared`가 바깥으로 맺은 Cloudflare Tunnel로만 들어온다(`https://api-dev.nomat.live` → `http://nginx:80`, 규칙은 Cloudflare 대시보드에서 관리).

| 네트워크 | 참여 서비스 |
|---|---|
| `edge` | cloudflared, nginx |
| `backend` | nginx, spring-app, alloy |
| `nomat-data` (외부에서 한 번 생성) | spring-app, db, elasticsearch, redis |
| `observability` | alloy, node-exporter, cloudflared |

- 앱은 데이터 서비스를 짧은 이름(`db`, `elasticsearch`, `redis`)으로 부른다. `nomat-data_elasticsearch`처럼 밑줄이 든 이름은 Java `URI`가 호스트로 해석하지 못한다
- 데이터 서비스는 `endpoint_mode: dnsrr`다. VIP는 유휴 TCP 연결을 약 15분 뒤 끊어 Hikari가 죽은 연결을 쓰게 된다
- DB를 직접 봐야 하면 런북의 "DB 접속"을 따른다

### Nginx

- `nomat-back_spring-app:8080`으로 리버스 프록시 (Swarm 서비스 디스커버리 사용)
- `/ws` 경로는 WebSocket 업그레이드 헤더 추가
- **actuator 관리 포트(8081) allow-list**: dev에서 actuator는 전용 관리 포트(8081)로 분리된다. nginx는 `upstream backend_mgmt`(`:8081`)로 `location = /info`만 공개 reverse proxy한다(버전 확인 통로). `/health`는 컨테이너 내부 healthcheck(`localhost:8081`) 전용, `/prometheus`는 Alloy scrape 전용 — 둘 다 nginx 미프록시이므로 공개 도달 불가(default-closed)

### Swarm config 업데이트 (Nginx / Alloy / Elasticsearch)

Docker Swarm config는 수정 시 키 값을 변경해야 적용된다. `nginx.conf`를 고치면 `app/compose.yml`의 `nginx_conf-N`을, `alloy-config.alloy`를 고치면 `alloy_config-N`을, `elasticsearch.yml`을 고치면 `data/compose.yml`의 `elasticsearch_yml-N`을 각각 증가시킨다.

### 재시작과 종료

- 모든 서비스는 재시작 횟수 상한이 없다. 부팅 때 앱이 MySQL보다 먼저 떠서 여러 번 실패해도 스스로 회복한다 (`depends_on`은 Swarm이 지원하지 않는다)
- **계획된 재시작은 항상 앱을 먼저 내린다**: `docker service scale nomat-back_spring-app=0` → 재시작 → `=2`. Redis와 앱이 함께 꺼지면 접속 중이던 멤버의 끊김이 기록되지 않아 유령 방이 남는다
- 데이터 볼륨은 이름이 고정되어 있다(`nomat-db-data`, `nomat-es-data`, `nomat-redis-data`). 스택을 다시 만들어도 남는다

### Grafana Cloud + Alloy

메트릭·로그는 self-hosted 백엔드(Kibana/Logstash/Prometheus/Grafana) 없이 Grafana Cloud로 push한다. Alloy와 node-exporter는 앱 스택에 하나씩만 둔다. 두 스택이 같은 Docker 소켓을 보므로 Alloy가 둘이면 모든 로그가 두 번 수집된다.

- **로그**: Alloy가 Docker socket(`/var/run/docker.sock:ro`)으로 컨테이너 stdout을 tail → **Loki**. `app` 라벨은 스택 이름(`nomat-back`/`nomat-data`)이고, 다른 컨테이너는 타깃 단계에서 버린다(`loki.source.docker`는 `relabel_rules`의 drop을 무시한다). spring-app JSON 로그의 `logType`/`level`만 라벨로 승격한다 (`requestId` 등 high-cardinality는 line content로 보존)
- **노드 메트릭**: `node-exporter:9100`을 scrape → **Mimir**. 모든 메트릭에 `node=mac-mini` external label이 붙는다. 값은 Mac 본체가 아니라 Docker VM의 것이다
- **앱 메트릭**: `discovery.docker`로 컨테이너를 열거하고 swarm service 라벨(`nomat-back_spring-app`)과 네트워크 이름 `backend`로 keep → replica별 타깃(컨테이너 이름을 `instance` 라벨로)으로 `<ip>:8081/prometheus`를 scrape. spring-app은 네트워크가 둘이라 `match_first_network = false`가 필요하다. `prometheus.relabel "app_allowlist"`가 `__name__` 화이트리스트로 송신을 제한해 Mimir 10k active series 예산을 하드캡한다
- **터널·백업**: `cloudflared:2000`에서 `cloudflared_tunnel_ha_connections`만, `nomat-metrics` 볼륨의 textfile에서 `nomat_backup_last_success_timestamp_seconds`를 수집한다. 이 볼륨을 읽기 전용으로 붙이면 "Filesystem in ReadOnly" critical 알림이 계속 울린다

### 백업

`backup/backup-mysql.sh`를 LaunchAgent가 매시간 실행한다. 한국 시각 04:00 이후이고 오늘 성공 기록이 없을 때만 덤프해 R2 버킷 `nomat-backup`에 올린다. ES는 백업하지 않고 `data/reindex-playlist.sh`로 다시 만든다.

### 환경변수

모든 비밀값은 서버의 `~/nomat/.env`(권한 600)에만 둔다. 키 목록은 `.env.example`에 있고, 값은 작은따옴표로 감싼다. CI 접속에 필요한 값만 GitHub Secrets에 둔다(`TS_OAUTH_CLIENT_ID`, `TS_OAUTH_SECRET`, `MAC_MINI_HOST`, `MAC_MINI_USER`, `MAC_MINI_SSH_KEY`, `MAC_MINI_KNOWN_HOSTS`).

### Spring App 배포 전략

- 2 replicas, rolling update (parallelism: 1, start-first) — 무중단 배포
- 헬스체크: `http://localhost:8081/health` (관리 포트, 컨테이너 내부 직접 호출 — nginx 우회. 30초 간격, 60초 시작 대기)

## 스크립트와 테스트

- macOS 기본 bash 3.2와 BSD 도구에서 동작해야 한다(연관 배열, `mapfile`, GNU 전용 옵션 금지). `shellcheck -x`를 통과해야 한다
- 변수 바로 뒤에 한글이 오면 `${var}`로 쓴다. bash 3.2는 한글 바이트를 변수 이름으로 읽는다
- bash 3.2는 `EXIT` 트랩이 있으면 `set -u` 오류로 죽어도 종료 코드가 0이 된다. 트랩을 쓰면 완료 표시 변수로 실패를 구분한다(`backup-mysql.sh`, `test/lib.sh` 참조)
- 테스트: `for t in infra/test/*_test.sh; do "$t" || echo "실패: $t"; done`. 대부분 가짜 `docker`를 쓰고, `alloy_test.sh`·`reindex_test.sh`·`stack_test.sh nginx`·`workflow_test.sh`는 로컬 Docker로 컨테이너를 띄운다
