# Design

## Context

동기와 변경 목록은 `proposal.md`를 본다. 설계에 영향을 주는 현재 상태는 다음과 같다.

- **현재 경로:** Route53 → CloudFront(HTTPS 종료) → 앱 EC2의 nginx:80 → spring-app(8080, 관리 8081). 데이터 EC2는 단독 compose로 MySQL 8.0.39, ES 9.0.4(nori), Redis 7.4.7을 돌린다. 앱 EC2는 Swarm이고, 두 EC2에 Alloy와 node-exporter가 각각 있다.
- **맥 미니:** Apple M6(arm64), 32GB, macOS 27.3, 여유 디스크 395GB. Docker Desktop(엔진 29.10.2, VM 메모리 약 8GB, Swarm 비활성), Tailscale 앱, SSH 켜짐, 잠자기 꺼짐, `autorestart 0`, FileVault 켜짐.
- **이미지:** `junroot0909/nomat`은 amd64 전용이다. MySQL, Redis, Alloy, node-exporter v1.9.1, `elasticsearch-nori:9.0.4`는 arm64를 지원한다.
- **저장소는 공개다.** 포크에서 온 PR의 코드가 서버에서 실행될 수 있는 구성은 쓸 수 없다.
- **방 데이터가 두 저장소에 걸쳐 있다.** 방과 멤버는 MySQL(`room`, `room_entry` 등)에, 활성 세션과 퇴장 유예 예약은 Redis에 있다. 방은 마지막 멤버의 퇴장으로만 삭제된다.

사용자가 정한 것: Cloudflare Tunnel 사용, 새 API 주소 `api-dev.nomat.live`, FileVault를 끄고 자동 복구.

용어: 이 문서에서 **서버**는 맥 미니, **운영 폴더**는 맥 미니의 `~/nomat`을 뜻한다.

## Goals / Non-Goals

**Goals:**
- 앱, 데이터, 관측을 맥 미니 한 대에서 돌리고 인프라 고정비를 없앤다.
- 배포, 재부팅, 데이터 서비스 지연을 사람 없이 견딘다.
- 공개 전환 전 어느 단계에서든 데이터 손실 없이 EC2로 되돌릴 수 있게 한다.

**Non-Goals:**
- 고가용성. 맥 미니나 집 인터넷이 멈추면 서비스도 멈춘다.
- 운영(prod) 환경 신설, 프로파일 이름 변경.
- 백엔드 도메인 코드 변경. 갑작스러운 정전으로 남는 유령 방을 자동 정리하는 기능은 별도 change로 다룬다(Risks 참조).
- 프론트 호스팅 이전. Netlify를 그대로 쓴다.

## Decisions

### D1: 앱과 데이터를 Swarm 스택 두 개로 나누고 네트워크로 격리한다

맥 미니에서 단일 노드 Swarm을 쓰고 스택을 `nomat-back`(앱, `infra/app`)과 `nomat-data`(데이터, `infra/data`)로 나눈다. 앱 스택은 CI가, 데이터 스택은 사람이 배포하므로 앱 배포가 DB를 재시작하지 않는다. Swarm을 유지하는 이유는 무중단 롤링 배포와 자동 롤백을 이미 쓰고 있고 compose에는 없기 때문이다.

| 네트워크 | 만드는 주체 | 참여 서비스 |
|---|---|---|
| `edge` (overlay) | 앱 스택 | cloudflared, nginx |
| `backend` (overlay, attachable) | 앱 스택 | nginx, spring-app, alloy |
| `nomat-data` (overlay, attachable, external) | 초기 설정에서 한 번 생성 | spring-app, db, elasticsearch, redis |
| `observability` (overlay) | 앱 스택 | alloy, node-exporter, cloudflared |

앱은 데이터 서비스를 짧은 이름 `db`, `elasticsearch`, `redis`로 부른다. `nomat-data_elasticsearch`처럼 밑줄이 든 이름은 Java `URI`가 호스트로 해석하지 못해 `ELASTICSEARCH_HOSTS`에 쓸 수 없다. `.env` 값은 `DB_URL=db:3306`, `ELASTICSEARCH_HOSTS=http://elasticsearch:9200`, `REDIS_HOST=redis`, `REDIS_PORT=6379`다.

데이터 서비스는 `endpoint_mode: dnsrr`로 둔다. 기본값인 VIP는 유휴 TCP 연결을 약 15분 뒤 끊는데, Hikari는 연결을 30분(`max-lifetime: 1800000`)까지 유휴로 들고 있어 끊긴 연결을 쓰게 된다.

버린 대안:
- 데이터를 단독 compose로 유지하고 `host.docker.internal`로 접속: Docker Desktop의 호스트 프록시를 거치게 되고 DB 포트를 Mac에 열어야 한다.
- 스택 하나로 통합: CI 배포가 DB 정의까지 바꿀 수 있다.
- 앱도 단독 compose: 롤링 배포와 롤백을 잃는다.

### D2: 어떤 서비스도 포트를 publish하지 않고 cloudflared로만 공개한다

두 스택 파일에서 `ports:`를 모두 없앤다. Swarm은 `127.0.0.1:` 지정을 무시하고 모든 인터페이스에 포트를 열기 때문에, 루프백 바인딩으로는 집 네트워크 노출을 막을 수 없다.

공개 경로는 앱 스택의 `cloudflared` 서비스다. 버전 태그를 고정하고 `tunnel --no-autoupdate --metrics 0.0.0.0:2000 run`으로 실행하며, 토큰은 환경변수 `TUNNEL_TOKEN`(`.env`의 `CLOUDFLARE_TUNNEL_TOKEN`)으로 준다. 터널은 Cloudflare 대시보드에서 관리하는 방식(remotely-managed)이고 공개 호스트 `api-dev.nomat.live` → `http://nginx:80` 규칙 하나만 둔다. `replicas: 1`, `order: start-first`, `stop_grace_period: 30s`다.

DB를 직접 봐야 할 때는 SSH로 들어가 `docker exec`를 쓴다. GUI 도구가 필요하면 `nomat-data` 네트워크에 붙인 임시 포워더 컨테이너를 `docker run -p 127.0.0.1:3306:3306`으로 띄우고 SSH 포트 포워딩으로 접속한다(단독 컨테이너는 루프백 바인딩이 적용된다). 절차는 런북에 적는다.

버린 대안: CloudFront + Funnel(사용자가 Cloudflare Tunnel을 선택), 공유기 포트포워딩(집 IP 노출).

### D3: API 주소는 `api-dev.nomat.live`, 로그인 쿠키 도메인은 `nomat.live`로 한다

Cloudflare 무료 인증서는 1단계 서브도메인까지만 지원한다. 바꾸는 값은 다음과 같다.

| 위치 | 새 값 |
|---|---|
| `back/src/main/resources/application.yml` dev `redirect-uri` | `https://api-dev.nomat.live/login/oauth2/code/discord` |
| 같은 파일 dev `jwt.domain` | `nomat.live` |
| `front/.env.development` | `VITE_SERVER_BASE_URL="https://api-dev.nomat.live"` |
| `infra/app/nginx.conf` `server_name` | `api-dev.nomat.live` |
| Discord 개발자 포털 | 새 리다이렉트 URI를 **추가**한다. 옛 URI는 AWS 정리 때 지운다 |

`app.cors.origins`(`https://dev.nomat.live`)는 그대로다. 쿠키 이름 `token`, HttpOnly, 경로, 만료, 토큰 형식도 그대로다. 옛 쿠키는 도메인이 `dev.nomat.live`라 새 주소로 전송되지 않고, 새 쿠키와 섞이지도 않는다. 사용자는 한 번 다시 로그인한다.

쿠키가 `nomat.live`의 모든 서브도메인으로 전송되므로, 이 도메인 아래에는 신뢰하는 서비스만 둔다. 버린 대안: `api.nomat.live`(나중에 쓸 운영용으로 남김), `api.dev.nomat.live` 유지(유료 인증서).

### D4: DNS는 기존 동작을 유지한 채 먼저 옮기고, 새 주소는 따로 연다

네임서버 이전과 서비스 전환을 분리한다.

1. Route53의 레코드 전체를 내보낸다. Cloudflare 자동 스캔은 빠뜨리는 레코드가 있으므로 믿지 않고, 내보낸 목록과 하나씩 대조한다.
2. Cloudflare Free 플랜에 `nomat.live` 영역을 만들고 모두 **DNS only**로 등록한다. `dev`는 `nomat.netlify.app` CNAME, `api.dev`는 CloudFront 배포 도메인 CNAME(현재 Route53 별칭 레코드), 그 밖의 인증서 검증 레코드도 그대로 옮긴다.
3. DNSSEC이 꺼져 있는지 확인한다. 2026-12-30 조회에서 DS 레코드는 없었다.
4. 새 네임서버에 직접 질의한 응답이 기존과 같은지 확인한 뒤 등록기관에서 네임서버를 바꾼다. Route53 영역은 AWS 정리 때까지 남긴다.

`api-dev`는 터널을 만들 때 Proxied로 추가된다. 영역 설정은 Always Use HTTPS 켜기, 최소 TLS 1.2, WebSockets 켜기, Bot Fight Mode 끄기다. Bot Fight Mode는 CI의 `/info` 확인과 WebSocket을 막을 수 있다.

### D5: 이미지는 arm64 러너에서 빌드하고 커밋 SHA로만 태그한다

`back-push-develop.yml`의 `build` 잡을 `ubuntu-24.04-arm` 러너로 바꾼다. 공개 저장소는 무료이고, QEMU 에뮬레이션보다 Gradle 빌드가 빠르다. `platforms: linux/arm64`를 명시하고 태그는 `junroot0909/nomat:<sha>`만 붙인다. `latest`는 더 갱신하지 않는다. EC2의 인프라 배포가 `latest`를 쓰므로, 전환 전에 arm64 `latest`가 올라가면 EC2가 깨진다.

`workflow_dispatch`로 develop이 아닌 브랜치에서 실행하면 빌드와 푸시만 하고, 배포 잡은 SHA 대신 `ping`을 보내 접속만 확인한다(D6). 리허설용 이미지를 이렇게 만들고, CI의 접속 경로도 전환 전에 시험한다. `infra-push-develop.yml`도 develop이 아닌 브랜치에서는 `ping`을 보낸다.

Apple M4 이후 Mac의 Docker에서 오래된 JDK가 SIGILL로 죽는 사례가 있어, ES에는 `ES_JAVA_OPTS`와 `CLI_JAVA_OPTS`에 `-XX:UseSVE=0`을 준다. SVE를 쓰지 않게 하는 옵션이라 다른 부작용은 없다. 앱의 베이스 이미지 `eclipse-temurin:17-jre-jammy`는 arm64에서 현재 17.0.21이라 옵션 없이 쓰고, 리허설에서 기동을 확인한다. SIGILL이 나면 `JAVA_TOOL_OPTIONS`에 같은 옵션을 더한다.

### D6: CI는 Tailscale로 접속하고 배포 전용 키로 정해진 명령만 실행한다

배포 잡은 GitHub 호스티드 러너에서 다음 순서로 돈다.

1. `tailscale/github-action@v4`로 사설망에 임시 참여한다(`oauth-client-id`, `oauth-secret`, `tags: tag:ci`, `ping: ${{ secrets.MAC_MINI_HOST }}`). OAuth 클라이언트 권한은 `auth_keys` 쓰기와 `tag:ci`뿐이다.
2. `MAC_MINI_KNOWN_HOSTS` 시크릿을 `known_hosts`로 쓰고 `StrictHostKeyChecking=yes`로 접속한다.
3. develop에서는 `ssh <user>@<host> <sha>`(백엔드) 또는 인자 없이(인프라) 실행하고, 다른 브랜치에서는 `ssh <user>@<host> ping`을 실행한다.

`MAC_MINI_HOST`는 맥 미니의 MagicDNS 이름(`<이름>.<tailnet>.ts.net`)이다. 서버의 `authorized_keys`에는 배포 키를 `restrict,command="$HOME/nomat/repo/infra/app/ci-entrypoint.sh"`로 등록한다(실제 등록 때는 절대 경로). 키가 유출되어도 임의 명령은 실행할 수 없다. `ci-entrypoint.sh`는 `SSH_ORIGINAL_COMMAND`가 `ping`이면 `docker version`이 응답하는지만 확인하고 아무것도 바꾸지 않은 채 끝낸다. 비어 있거나 `^[0-9a-f]{40}$`이면 배포를 진행하고 그 밖의 값은 거부한다. 배포할 때는 `git fetch origin develop && git reset --hard origin/develop`을 실행한 뒤 `deploy.sh`를 `exec`한다. 푸시된 SHA가 아니라 항상 최신 develop의 설정을 쓰며, SHA는 이미지 태그로만 쓴다. 저장소는 초기 설정에서 HTTPS로 한 번 clone한다(공개라 인증이 필요 없다).

Tailscale 접근 정책은 다음과 같다. 기본값인 "모두 허용" 규칙을 남기면 `tag:ci` 제한이 무의미하므로 바꾼다.

```json
{
  "tagOwners": { "tag:ci": ["autogroup:admin"], "tag:server": ["autogroup:admin"] },
  "acls": [
    { "action": "accept", "src": ["autogroup:member"], "dst": ["*:*"] },
    { "action": "accept", "src": ["tag:ci"], "dst": ["tag:server:22"] }
  ]
}
```

맥 미니에 `tag:server`를 붙이고 키 만료를 끈다. 만료되면 CI와 원격 접속이 함께 끊긴다. SSH 서버는 macOS 기본 기능을 쓰고, `/etc/ssh/sshd_config.d/`에 `PasswordAuthentication no`, `KbdInteractiveAuthentication no`를 두어 공개키 인증만 허용한다. 집 네트워크에서도 22번 포트는 보이지만 등록된 키가 없으면 들어올 수 없다. 공유기에서는 포트를 열지 않는다.

GitHub Secrets: `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_SECRET`, `MAC_MINI_HOST`, `MAC_MINI_USER`, `MAC_MINI_SSH_KEY`, `MAC_MINI_KNOWN_HOSTS`를 추가한다. `EC2_*`는 AWS 정리 때 지운다.

버린 대안: self-hosted runner(공개 저장소라 외부 코드 실행 위험), 서버가 주기적으로 새 이미지를 가져오는 방식(배포 실패가 CI에 드러나지 않음).

### D7: 배포 로직은 `infra/app/deploy.sh` 하나로 모으고 스스로 결과를 판정한다

두 워크플로에 복제된 인라인 스크립트를 없앤다. `deploy.sh [IMAGE_TAG]`의 동작은 다음과 같다.

1. `PATH`에 `/usr/local/bin`을 더하고 `DOCKER_CONFIG=$HOME/nomat/docker-config`를 쓴다. 비대화형 SSH의 PATH에는 `docker`가 없고, Docker Desktop의 기본 설정은 키체인을 쓰는데 SSH 세션에서는 키체인이 잠겨 있다. 이 폴더의 `config.json`은 `{}`로 두고, 접속 대상은 `DOCKER_HOST=unix://$HOME/.docker/run/docker.sock`으로 지정한다. 이미지는 모두 공개라 로그인이 필요 없다.
2. `~/nomat/.env`를 `set -a; . file; set +a`로 읽는다. 값은 작은따옴표로 감싼다. 기존 `export $(xargs < .env)`는 특수문자가 든 값을 깨뜨린다.
3. 태그를 정한다. 인자가 있으면 그 값을, 없으면 실행 중인 `nomat-back_spring-app`의 이미지 태그(`docker service inspect --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}'`에서 `@sha256:…`을 떼고 마지막 `:` 뒤)를 쓴다. 둘 다 없으면 실패한다. 첫 배포는 서비스가 없으므로 항상 태그를 인자로 준다. `compose.yml`은 `${NOMAT_TAG:?}`로 바꿔 `latest`로 떨어지지 않게 한다.
4. 배포 직전 `UpdateStatus.StartedAt`을 기록하고(서비스나 값이 없으면 빈 문자열), `NOMAT_TAG`를 export한 뒤 `docker stack deploy --prune -c compose.yml nomat-back`을 실행한다. 지금 쓰는 `docker stack config | docker stack deploy -c -`는 변수를 두 번 치환해 값에 든 `$`를 망가뜨리므로 쓰지 않는다. 데이터 스택도 마찬가지다.
5. 배포 후 15초를 기다린 다음 최대 10분 동안 5초 간격으로 확인한다. Swarm은 서비스를 갱신할 때 `UpdateStatus`를 비우고 실제로 교체할 태스크가 있을 때만 다시 채우므로, 상태를 다음과 같이 해석한다.

   | 읽은 상태 | 판정 |
   |---|---|
   | 비어 있음 | 교체할 태스크가 없거나 아직 시작 전. 아래 성공 조건으로 판단 |
   | `completed` | 아래 성공 조건으로 판단 |
   | `updating` | 계속 기다림 |
   | `paused`, `rollback_*`이고 `StartedAt`이 배포 전과 다름 | 이번 배포의 실패. 즉시 실패로 끝냄 |
   | `paused`, `rollback_*`이고 `StartedAt`이 배포 전과 같음 | 과거 기록. 비어 있는 것과 같게 취급 |

   성공 조건은 spring-app 서비스의 이미지 태그가 요청한 태그와 같고, `docker service ps --filter desired-state=running`의 spring-app 태스크가 모두 요청한 태그로 `Running`이며, 스택의 모든 서비스(`docker stack services nomat-back --format '{{.Name}} {{.Replicas}}'`)가 실행 수 = 목표 수인 것이다. 이 조건이 **연속 3번** 맞아야 성공이다. 15초 대기와 연속 확인은 배포 직후 상태가 비어 있고 옛 태스크가 아직 2/2로 보이는 순간을 성공으로 오판하지 않게 한다.
6. 시간이 초과되면 0이 아닌 코드로 끝낸다. `docker stack deploy`는 자동 롤백이 일어나도 0을 반환하므로 종료 코드를 믿지 않는다.

데이터 스택은 `infra/data/deploy.sh`로 사람이 배포한다. 같은 방식으로 `.env`를 읽고 `nomat-data`를 배포한다.

### D8: 배포는 한 번에 하나씩, 대기 중인 배포를 버리지 않고 실행한다

두 워크플로의 배포 잡에 같은 동시성 그룹을 둔다.

```yaml
concurrency:
  group: deploy-mac-mini
  queue: max
```

기본값(`single`)은 새 실행이 오면 대기 중이던 실행을 취소해 그 배포가 사라진다. `back-push-develop.yml`에는 워크플로 수준 그룹 `back-push-develop`(`queue: max`)도 둔다. 뒤 커밋의 빌드가 먼저 끝나 앞 커밋이 나중에 배포되는 역전을 막기 위해서다.

서버는 항상 `origin/develop`의 최신 `infra/app`을 쓴다. 인프라 배포가 먼저 끝나면 기존 이미지를 유지하고, 이어서 백엔드 배포가 새 이미지로 바꾼다. 순서가 반대여도 인프라 배포가 실행 중인 새 이미지를 유지하므로 결과가 같다.

### D9: 재부팅 후 자동 복구를 위해 macOS와 재시작 정책을 함께 바꾼다

**macOS와 앱 (수동 설정, 런북에 기록)**
- FileVault를 끄고, 운영 사용자로 자동 로그인을 켠다. 로그인 직후 화면이 잠기도록 화면 보호기 암호 요구를 즉시로 둔다.
- `sudo pmset -a autorestart 1 sleep 0`
- Docker Desktop은 설정의 "Start Docker Desktop when you sign in"으로, Tailscale은 앱의 "Launch at login"으로 로그인할 때 실행한다. Docker VM이 뜨면 Swarm이 저장된 상태대로 모든 서비스를 다시 시작하므로 별도 기동 스크립트는 없다. Docker Desktop의 자동 업데이트와 macOS 업데이트 자동 설치를 끈다. 업데이트는 점검 시간에 직접 한다.
- Docker Desktop 자원: 메모리 16GB, 디스크 이미지 한도 128GB, Resource Saver 끄기. 한도가 Mac의 여유 공간(395GB)보다 작아 컨테이너가 Mac 디스크를 채울 수 없다.

**Swarm**
- `docker swarm init --advertise-addr 127.0.0.1 --listen-addr 127.0.0.1:2377`로 초기화한다. 재부팅 때 VM의 IP가 바뀌어도 Swarm이 깨지지 않는다. 노드가 하나라 외부에 알릴 주소가 필요 없다.

**재시작 정책**
- spring-app의 `max_attempts: 3`을 없앤다. 부팅 때 MySQL보다 앱이 먼저 떠서 세 번 실패하면 영영 다시 시작하지 않는다. `condition: any`, `delay: 10s`로 둔다. 배포 때의 무한 재시도는 `failure_action: rollback`과 D7의 시간 제한이 막는다. Swarm은 `depends_on`을 지원하지 않으므로 기동 순서는 이 재시도로만 맞춘다.
- 데이터 서비스도 `condition: any`로 둔다. 현재 compose의 MySQL과 Redis에는 재시작 정책이 없다.

복구 시험은 `sudo shutdown -r now`부터 외부에서 `/info`가 200을 반환할 때까지 시간을 재서 10분 이내인지 확인한다. 전원 차단 시험은 앱을 0개로 줄인 상태에서 한 번 한다.

버린 대안: FileVault 유지(재부팅마다 암호 입력이 필요해 사용자가 제외).

### D10: 데이터 서비스는 이름을 고정한 볼륨과 넉넉한 종료 시간을 쓴다

| 서비스 | 볼륨 | 설정 |
|---|---|---|
| db (`mysql:8.0.39`) | `nomat-db-data` | `stop_grace_period: 60s`, healthcheck `mysqladmin ping -h 127.0.0.1` (초기화 중인 임시 서버를 준비 완료로 보지 않음) |
| elasticsearch (`junroot0909/elasticsearch-nori:9.0.4`) | `nomat-es-data` | `stop_grace_period: 60s`, 힙 512MB 유지, 메모리 한도 2GB |
| redis (`redis:7.4.7`) | `nomat-redis-data` | `--appendonly yes` |

위 표에 없는 설정은 현재 `infra/data/compose.yml` 값을 그대로 옮긴다. MySQL은 `MYSQL_ROOT_PASSWORD`, `MYSQL_DATABASE=nomat`, `MYSQL_USER`, `MYSQL_PASSWORD`, ES는 `node.name`, `ELASTIC_PASSWORD`, `discovery.type=single-node`, `xpack.license.self_generated.type=basic`이다. Redis는 지금처럼 비밀번호가 없다. 앱이 Redis 비밀번호 설정을 갖고 있지 않고, `nomat-data` 네트워크에서만 닿기 때문이다. ES healthcheck는 `curl -s -o /dev/null http://localhost:9200`(인증 실패 응답도 기동으로 봄), Redis는 `redis-cli ping`이다. db와 redis에는 메모리 한도를 두지 않는다.

모두 `replicas: 1`, `update_config.order: stop-first`다. 두 MySQL이 같은 볼륨을 동시에 여는 일을 막는다. `elasticsearch.yml`은 Swarm config로 넣는다(`:Z` 마운트 옵션은 제거). Redis를 영속화하는 이유는 이미 기록된 퇴장 유예 예약과 활성 세션이 재시작 뒤에도 남게 하기 위해서다.

다만 한 서버에서는 재부팅이나 Docker 재시작 때 Redis와 spring-app이 동시에 종료된다. Redis가 먼저 꺼지면 앱이 접속 중이던 멤버의 끊김을 기록하지 못해 방이 남는다. EC2에서는 Redis가 다른 서버에 있어 생기지 않던 문제다. 그래서 **계획된 재시작**(macOS·Docker 업데이트)은 항상 이 순서로 한다.

1. `docker service scale nomat-back_spring-app=0`으로 앱만 먼저 내려 끊김을 Redis에 기록하게 한다.
2. 재시작한다.
3. `docker service scale nomat-back_spring-app=2`로 되돌린다. sweeper가 만료된 예약을 처리해 방을 정리한다.

계획되지 않은 재시작은 Risks에 적은 대로 받아들인다.

spring-app은 메모리 한도 2GB와 `JAVA_TOOL_OPTIONS=-XX:MaxRAMPercentage=50`을 준다. 한도가 없으면 JVM이 VM 전체 메모리(16GB)를 기준으로 힙을 잡는다. `JAVA_TOOL_OPTIONS`는 기동 때 stderr에 한 줄을 남기며, 이 줄은 JSON이 아니라서 라벨 없이 저장될 뿐이다.

### D11: 관측 에이전트를 하나로 합치고 노드 라벨을 `mac-mini`로 바꾼다

두 스택이 같은 Docker 소켓을 보므로 Alloy가 둘이면 모든 로그가 두 번 수집된다. 앱 스택의 Alloy와 node-exporter만 남기고, 데이터 스택의 것과 `infra/data/alloy-config.alloy`는 지운다.

`infra/app/alloy-config.alloy` 변경:
- `node` 라벨과 external label, node-exporter의 `instance`를 `mac-mini`로 바꾼다.
- 로그의 `app` 라벨은 고정값 대신 컨테이너 라벨 `com.docker.stack.namespace`에서 가져온다. 스택 이름이 기존 라벨 값과 같아(`nomat-back`, `nomat-data`) 대시보드 쿼리가 그대로 동작한다. 이 라벨이 `nomat-(back|data)`가 아닌 컨테이너의 로그는 버린다.
- cloudflared(`cloudflared:2000`)를 `job="cloudflared"`로 scrape하고 `cloudflared_tunnel_ha_connections|up`만 보낸다.
- spring-app scrape는 지금처럼 네트워크 이름 `backend`로 거른다. spring-app이 네트워크 두 개에 붙어도 대상이 중복되지 않는다.

node-exporter는 `v1.9.1`로 버전을 고정하고 볼륨 `nomat-metrics`를 `/textfile`에 붙여 `--collector.textfile.directory=/textfile`로 백업 지표(D12)를 읽는다. 이 볼륨은 **읽기 전용으로 붙이지 않는다.** node-exporter는 읽기 전용 마운트를 `node_filesystem_readonly = 1`로 보고하고, 기존 critical 규칙 "Filesystem in ReadOnly / Error"가 라벨 조건 없이 이 값을 보므로 첫 배포부터 계속 울린다. Docker Desktop에서 node-exporter가 보는 디스크, 메모리, CPU는 Mac이 아니라 **Docker VM**의 값이다. DB가 쓰는 디스크와 메모리가 VM 안에 있으므로 알림 대상으로는 맞다.

Grafana Cloud UI에서 바꾸고 `infra/grafana/`에 다시 내보낼 것:

| 대상 | 변경 |
|---|---|
| 규칙 "Filesystem Space Available" (critical, `< 0.10`) | `node="data"` → `node="mac-mini"` |
| 규칙 "Filesystem Used" (warning, `< 0.15`) | `node="app"` → `node="mac-mini"` |
| spring-app 대시보드 새 패널 + critical 규칙 "Tunnel connections" | `sum(cloudflared_tunnel_ha_connections{job="cloudflared"}) < 1`, 5분, NoData = Alerting |
| spring-app 대시보드 새 패널 + warning 규칙 "Backup age" | `time() - max(nomat_backup_last_success_timestamp_seconds) > 93600`, NoData = Alerting |

새 패널은 "Up / replicas"와 같은 stat 유형이다. 임계값은 터널이 1 미만이면 빨강, 백업 경과 시간이 26시간 이상이면 빨강이다. 두 규칙은 기존 폴더 `nomat`, 평가 그룹 `nomat-1m`(1분 주기)에 두고 `severity` 라벨은 터널 `critical`, 백업 `warning`이다. 백업 규칙은 10분 지속될 때 울린다. 연락처는 기존 라우팅이 라벨로 정한다.

앞의 두 규칙은 NoData가 OK라서, 라벨을 바꾸지 않으면 아무 경고 없이 영원히 울리지 않는다. 맥 미니 전원이 꺼진 경우는 기존 "Up / replicas" 규칙(1분 주기, 2분 지속, NoData = Alerting)이 10분 안에 잡는다.

### D12: 백업은 매시간 확인하고 그날 성공한 백업이 없으면 실행한다

`infra/backup/backup-mysql.sh`를 운영 사용자의 LaunchAgent(`infra/backup/live.nomat.backup.plist`, `RunAtLoad` + `StartInterval 3600`)로 돌린다. `infra/backup/install.sh`가 plist의 홈 경로를 채워 `~/Library/LaunchAgents/`에 복사하고 `launchctl bootstrap gui/$(id -u)`로 등록한다. plist는 `~/nomat/repo/infra/backup/backup-mysql.sh`를 직접 실행하므로 스크립트 수정은 배포와 함께 반영된다. 정해진 시각 예약(`StartCalendarInterval`)은 전원이 꺼진 동안 놓친 실행을 다음 날까지 건너뛴다. 스크립트는 `TZ=Asia/Seoul` 기준 04:00 이후이고 오늘 성공 기록이 없을 때만 백업하므로, 언제 켜져도 한 시간 안에 따라잡고 실패하면 다음 시간에 다시 시도한다.

1. `db` 컨테이너에서 `mysqldump --single-transaction --quick --routines --triggers --events --no-tablespaces --set-gtid-purged=OFF nomat`을 실행해 `gzip`으로 압축한다. 비밀번호는 컨테이너의 `MYSQL_ROOT_PASSWORD`를 `MYSQL_PWD`로 넘겨 프로세스 목록에 드러나지 않게 한다.
2. `set -o pipefail`에 더해 덤프 끝의 `-- Dump completed`를 확인한다. 실패하면 업로드하지 않고 임시 파일을 지운다.
3. `docker run --rm -i`로 띄운 `rclone/rclone` 컨테이너(버전 고정)에 `RCLONE_CONFIG_R2_*` 환경변수(`TYPE=s3`, `PROVIDER=Cloudflare`, `ACCESS_KEY_ID`, `SECRET_ACCESS_KEY`, `ENDPOINT`, `NO_CHECK_BUCKET=true`)를 주고 표준 입력으로 넘겨 R2 버킷 `nomat-backup`의 `mysql/nomat-YYYY-MM-DD.sql.gz`로 올린다. 원격 크기가 로컬과 같은지 확인하고, 다르면 원격 파일을 지우고 실패로 끝낸다. `NO_CHECK_BUCKET`이 없으면 rclone이 올리기 전에 버킷 확인·생성을 시도하는데, 객체 권한만 가진 토큰은 이 요청이 거부될 수 있다(https://rclone.org/s3/ 의 R2 항목).
4. 성공했을 때만 `~/nomat/state/last-backup`을 갱신하고, `nomat-metrics` 볼륨을 붙인 일회용 `alpine` 컨테이너로 `nomat_backup_last_success_timestamp_seconds`를 임시 파일 → 이름 변경으로 기록한다. Mac 폴더를 Swarm 서비스에 직접 마운트하지 않기 위해서다.

로그인 직후 Docker가 아직 준비되지 않았으면 실패로 끝나고 한 시간 뒤 다시 시도한다. 동시에 두 번 도는 것은 잠금 폴더(`mkdir ~/nomat/state/backup.lock`)로 막고, 2시간이 지난 잠금은 버린다.

R2 버킷은 비공개이고 API 토큰은 이 버킷의 객체 읽기·쓰기로 제한한다. 30일 보관은 버킷 수명 주기 규칙으로 처리한다. 무료 한도(10GB-월)를 넘지 않는지 첫 백업 크기 × 30으로 확인한다. ES는 백업하지 않는다. 원본이 MySQL이라 D13의 스크립트로 다시 만든다. 버린 대안: 맥북으로 백업(자주 꺼져 있음).

### D13: MySQL은 덤프로 옮기고 검색 인덱스는 MySQL에서 다시 만든다

- **MySQL:** 같은 버전(8.0.39) 사이의 논리 덤프다. CPU 아키텍처와 무관하고 백업·복원 절차와 같아 복원 연습도 겸한다. `flyway_schema_history`도 포함되어 새 서버의 Flyway는 아무것도 실행하지 않는다.
- **검증:** 복원 직후 앱을 띄우기 전에 양쪽의 모든 테이블에서 `COUNT(*)`와 `CHECKSUM TABLE`을 비교한다.
- **방 테이블 비우기:** 검증 후 `room`, `room_entry`, `room_playlist_track`, `room_track_additional_title`을 `TRUNCATE`한다. Redis를 비운 채 방만 옮기면 퇴장 예약과 세션이 없어 아무도 지울 수 없는 유령 방이 된다.
- **이벤트 발행 기록:** 쓰기를 멈추기 전에 `event_publication`이 비었는지 확인한다. 남아 있어도 함께 옮겨지고, 새 서버의 재시도 스케줄러가 처리한다.
- **Elasticsearch:** 옮기지 않고 다시 색인한다. `PlaylistDocument`의 필드는 `id`, `title`, `description`뿐이고 모두 `playlist` 테이블에 있다. `infra/data/reindex-playlist.sh`가 다음을 한다.
  1. `playlist-v2` 인덱스가 있는지 확인하고, 없으면 실패한다. 인덱스는 앱이 기동할 때 nori 설정과 함께 만든다. 없는 상태에서 문서를 넣으면 ES가 기본 분석기로 인덱스를 자동 생성해 한국어 검색이 깨진다.
  2. 기존 문서를 `_delete_by_query`로 모두 지운다.
  3. MySQL의 `JSON_OBJECT`로 만든 `_bulk` 본문(`_id`는 플레이리스트 ID, 본문은 `id`, `title`, `description`, `_class: "playlist"`)을 utf8mb4로 넣는다.
  4. 응답의 `errors`가 `false`이고 문서 수가 `playlist` 행 수와 같은지 확인한다. 다르면 실패한다.

  쓰기가 없는 동안에만 실행한다. 컨테이너 이름은 환경변수(`DB_CONTAINER`, `ES_CONTAINER`)로 바꿀 수 있어 되돌릴 때 EC2에서도 쓴다. 검증은 문서 수와 한국어 검색어 5개의 결과 집합 비교다.
- **전송:** 맥북을 거쳐 SSH 스트림으로 보낸다. EC2에 Tailscale을 설치하지 않는다.

명령의 형태는 다음과 같다. 정확한 호스트와 볼륨 이름은 런북에 채운다.

```bash
# 맥북에서 실행
ssh ec2-data 'docker exec db sh -c "MYSQL_PWD=\$MYSQL_ROOT_PASSWORD mysqldump -uroot --single-transaction --quick --routines --triggers --events --no-tablespaces --set-gtid-purged=OFF nomat | gzip"' > nomat.sql.gz
```

버린 대안: MySQL 복제로 무중단 전환(저트래픽 dev 서비스에 과함). ES 볼륨 복사(EC2의 ES를 멈춰야 해서 전환 전에 연습할 수 없고, 빈 볼륨을 새 ES가 먼저 초기화하지 않게 순서를 맞춰야 함).

### D14: AWS는 14일 뒤 승인을 받아 지운다

전환 후 14일 동안 EC2는 **중지** 상태로 남긴다. 삭제 조건은 R2 백업 복원 연습 성공, 재부팅 복구 시험 성공, 14일간 critical 장애 없음, 그리고 사용자의 명시적 승인이다. 순서는 최종 EBS 스냅샷 또는 덤프 보관 확인 → CloudFront → EC2와 EBS → 탄력적 IP → 보안 그룹 → 스냅샷 → ACM 인증서 → Route53 영역(Cloudflare 네임서버가 응답하는지 확인한 뒤)이다. 이어서 Cloudflare의 `api.dev`와 옛 검증 레코드, Discord의 옛 URI, `EC2_*` 시크릿을 지운다.

도메인이 Route53에 등록되어 있다면 **도메인 등록은 지우지 않는다.** 영역(hosted zone)과 등록은 별개다.

### D15: 문서와 비밀값의 위치를 새 구조에 맞춘다

- `infra/runbook/mac-mini.md`를 새로 만들어 초기 설정, 전환, 되돌리기, 복원, DB 접속, 유령 방 정리, AWS 정리 절차를 담는다.
- `CLAUDE.md`, `infra/CLAUDE.md`, `front/CLAUDE.md`, `openspec/config.yaml`, `infra/grafana/README.md`의 EC2, 두 노드, 옛 주소 설명을 고친다.
- 저장소에는 키 이름만 담은 `infra/.env.example`을 둔다. 키 목록은 아래 표와 같다. 실제 값은 `~/nomat/.env`(권한 600)에만 있다. FileVault를 끄므로 디스크를 훔치면 읽힌다. 그래서 외부 서비스 토큰은 표의 권한만 준다.

| 키 | 쓰는 곳 | 권한과 값 |
|---|---|---|
| `SPRING_PROFILES_ACTIVE` | 앱 | `dev` |
| `DB_URL`, `ELASTICSEARCH_HOSTS`, `REDIS_HOST`, `REDIS_PORT` | 앱 | D1의 값 |
| `DB_USERNAME`, `DB_PASSWORD` | 앱, 데이터 | 기존 값 |
| `DB_ROOT_PASSWORD` | 데이터 | 새로 만든다 |
| `ELASTICSEARCH_USERNAME`, `ELASTICSEARCH_PASSWORD` | 앱 | `elastic`, `ELASTIC_PASSWORD`와 같은 값 |
| `ELASTIC_PASSWORD` | 데이터 | 새로 만든다 |
| `JWT_KEY` | 앱 | 기존 값 |
| `OAUTH2_CLIENT_REGISTRATION_DISCORD_CLIENT_ID`, `OAUTH2_CLIENT_REGISTRATION_DISCORD_CLIENT_SECRET` | 앱 | 기존 값 |
| `GRAFANA_CLOUD_LOKI_URL`, `GRAFANA_CLOUD_LOKI_USER`, `GRAFANA_CLOUD_MIMIR_URL`, `GRAFANA_CLOUD_MIMIR_USER`, `GRAFANA_CLOUD_API_TOKEN` | Alloy | 기존 값, 로그·메트릭 쓰기만 |
| `CLOUDFLARE_TUNNEL_TOKEN` | cloudflared | 이 터널 하나 |
| `R2_ENDPOINT`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` | 백업 | `nomat-backup` 버킷 객체 읽기·쓰기 |

`NOMAT_TAG`는 `.env`에 두지 않고 `deploy.sh`가 정한다.

운영 폴더 구조:

```
~/nomat/
  repo/            저장소 (ci-entrypoint.sh가 origin/develop으로 맞춤)
  .env             비밀값 (600)
  docker-config/   키체인을 쓰지 않는 Docker CLI 설정
  state/           마지막 백업 날짜(last-backup), 잠금(backup.lock)
  logs/            백업 로그
```

## Impact Map

| Entry point | State touched | Relation to this change | Action | Decisions |
|---|---|---|---|---|
| `GET /players/me`, OAuth 로그인 성공 처리 | `player` 읽기·쓰기, 쿠키 `token` | 쿠키 도메인과 리다이렉트 URI가 바뀜 | 설정값 변경, Discord URI 추가, 로그인 확인 | D3 |
| `/playlists` 생성·수정·삭제·조회 | `playlist`, `track`, `event_publication`, ES `playlist-v2` 읽기 | 저장 위치가 바뀜. 전환 중 쓰기가 유실될 수 있음 | 쓰기 중지 후 덤프, 체크섬 비교 | D1, D13 |
| `/favorite-playlists` 추가·삭제 | `favorite_playlist` | 위와 같음 | 위와 같음 | D13 |
| `/rooms` 조회·생성 | `room` 계열 4개 테이블 | Redis 없이 옮기면 유령 방이 됨 | 방 테이블 비우기 | D13 |
| STOMP `/ws` CONNECT와 `/rooms/{leave,start,end,pass,chat}` | Redis 세션·유예·라운드 키, `room_entry` | Cloudflare와 터널을 거침. 유휴 연결이 끊길 수 있음 | 기존 10초 하트비트 유지, 5분 유휴 시험 | D2 |
| `RoomDisconnectListener`, `PendingLeaveSweeper` | Redis `rooms:pending-leaves`, `room` 계열 | 한 서버라 재부팅 때 Redis와 앱이 함께 꺼져 끊김이 기록되지 않음 | Redis 영속화, 계획된 재시작 순서, 나머지는 위험 수용 | D10 |
| `RoundDeadlineSweeper` | Redis `round:*`, `rounds:deadlines:*` | 위치만 바뀜 | — | — |
| `RoomEventListener` → `RoomEventRedisSubscriber` | Redis Pub/Sub `room:{id}:events` | 위치만 바뀜. replica 2개 유지 | — | — |
| `EsPlaylistSyncHandler` | ES `playlist-v2` 쓰기 | 새 서버의 인덱스가 비어 있음 | MySQL에서 다시 색인, 문서 수 비교 | D1, D13 |
| `PlaylistDeletedHandler`, `EventPublicationRetryScheduler` | `event_publication`, `favorite_playlist` | 미완료 이벤트가 함께 옮겨짐 | 전환 전 비었는지 확인 | D13 |
| Flyway(앱 기동) | `flyway_schema_history` | 복원한 이력을 읽음 | 이력 포함 덤프 | D13 |
| 관리 포트 `/health` (Swarm healthcheck) | Redis Pub/Sub, DB·ES 연결 | 부팅 때 데이터 서비스보다 먼저 떠서 실패할 수 있음 | 재시도 상한 제거 | D9 |
| 관리 포트 `/info` (nginx 공개) | 없음 | 공개 주소가 바뀜 | `server_name` 변경 | D3 |
| 관리 포트 `/prometheus` (Alloy scrape) | Mimir | 노드 라벨이 바뀜 | 라벨 변경 | D11 |
| `back-push-develop.yml` | Docker Hub 이미지, 앱 스택 | amd64 빌드, EC2 배포 | arm64 빌드, 새 배포 경로 | D5, D6, D7, D8 |
| `infra-push-develop.yml` | 앱 스택 | `latest`로 앱 버전을 바꿈 | 실행 중인 태그 유지 | D6, D7, D8 |
| `front-push-develop.yml` | Netlify 번들의 API 주소 | 옛 주소로 빌드됨 | `.env.development` 변경 | D3 |
| `front-legacy/.env.development` | 옛 API 주소 | 배포 워크플로가 없는 옛 프론트 | — | — |
| `front-pull-request.yml` | Netlify 프리뷰 | production 모드 빌드라 `.env.development`를 읽지 않음 | — | — |
| `infra/data/compose.yml` 수동 배포 | MySQL, ES, Redis 볼륨 | Swarm 스택으로 바뀜 | 다시 작성, `deploy.sh` 추가 | D1, D7, D10 |
| Alloy 2개와 node-exporter 2개 | Loki, Mimir | 한 서버에서 로그가 중복 수집됨 | 하나로 통합 | D11 |
| Grafana 알림 규칙 `node="data"`, `node="app"` | Mimir 라벨 | 라벨이 사라져 조용히 멈춤 | 규칙 수정 후 다시 내보내기 | D11 |
| 로컬·테스트의 `ContainerConfiguration` | Testcontainers | `elasticsearch-nori:9.0.4`를 그대로 사용 | — | — |
| Route53, CloudFront, Discord 포털 | DNS, 리다이렉트 URI | 공개 경로가 바뀜 | DNS 이전, URI 추가, 최종 삭제 | D3, D4, D14 |

How found: `back/src/main/kotlin`에서 `@(Get|Post|Put|Delete|Patch|Request)Mapping`, `@MessageMapping`, `@Scheduled`, `@EventListener`, `@TransactionalEventListener`, `@ApplicationModuleListener`, `ApplicationRunner`를 검색했다. 저장소별로는 `JpaRepository|ElasticsearchRepository|ElasticsearchOperations|JdbcTemplate|nativeQuery`와 `StringRedisTemplate|RedisTemplate|convertAndSend`를 쓰는 파일을 찾아 호출자를 따라갔다. 주소는 `api.dev.nomat|dev.nomat|EC2`를 저장소 전체에서, 라벨은 `infra/grafana`에서 `node=`를 검색했다. 스크립트성 쓰기는 `.github/workflows`와 `infra`의 모든 파일을 읽어 확인했다.

## Reuse Map

| Existing code | How it is reused |
|---|---|
| `.github/workflows/back-push-develop.yml`의 수렴 확인 루프 | `deploy.sh`로 옮기고 이미지 태그·전체 서비스·과거 상태 판정을 더함 |
| `infra/app/compose.yml`의 `update_config`(start-first, rollback) | 그대로 유지 |
| `infra/app/compose.yml`의 `nginx_conf-N`, `alloy_config-N` 버전 키 | 같은 방식으로 `nginx_conf-6`, `alloy_config-4`로 올리고 `elasticsearch_yml-1`을 추가 |
| `infra/app/alloy-config.alloy`의 relabel·allow-list 구조 | cloudflared scrape와 `app` 라벨에 같은 패턴 적용 |
| `infra/app/nginx.conf`의 `/info`, `/ws`, `/` 라우팅 | `server_name`만 변경 |
| `WebSocketConfiguration`의 10초 STOMP 하트비트 | Cloudflare 유휴 종료를 막는 데 그대로 사용 |
| `infra/grafana/README.md`의 패널 미러링·재내보내기 규칙 | 새 알림 2개를 같은 규칙으로 추가 |

## Prior Art

| Source | Practice | Pitfall | Handled by |
|---|---|---|---|
| https://github.com/docker/cli/issues/6752 | Inspect each service's update state after deploy | `stack deploy` exits 0 after an automatic rollback | D7 |
| https://github.com/moby/moby/issues/32299 | Publish no Swarm ports; use overlay networks | Swarm ignores `127.0.0.1:` and publishes on all interfaces | D2 |
| https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency | Serialize deploys in one concurrency group | A newer run cancels the pending one, losing its deploy | D8 |
| https://hub.docker.com/hardened-images/catalog/dhi/node-exporter/guides | Measure the macOS host separately | node-exporter reports the Docker VM, not the Mac | D9, D11, Risk |
| https://developers.cloudflare.com/dns/zone-setups/full-setup/setup/ | Turn off DNSSEC and compare all records before the switch | Active DNSSEC breaks the domain; the scan misses records | D4 |
| https://docs.docker.com/engine/swarm/admin_guide/ | Use a fixed advertise address | A changed IP destabilizes the swarm on reboot | D9 |
| https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html | Add a catch-up run at boot | A job missed while powered off waits for its next time | D12, RF3 |
| https://discuss.elastic.co/t/startup-failure-arch64-crashes-arm64-fedora-rocky9-centos9-macbook-m4-docker/371708 | Update the JDK or set `-XX:UseSVE=0` | JVM dies with SIGILL in Docker on an M4 Mac | D5 |

## Risks / Trade-offs

- [맥 미니, 집 전원, 집 인터넷이 단일 장애점] → 고가용성은 목표가 아니다. 전원·터널 단절 알림과 자동 복구로 중단 시간을 줄인다.
- [FileVault를 꺼서 도난 때 사용자 데이터와 비밀값이 노출됨] → 사용자가 받아들인 위험. 토큰 권한을 최소화하고, 런북에 도난 시 폐기할 토큰 목록을 둔다.
- [정전이나 비정상 재부팅처럼 계획되지 않은 재시작 때 접속 중이던 멤버의 끊김이 기록되지 않아 유령 방이 남음] → 재접속하지 않은 멤버가 있는 방만 남고, 계정과 플레이리스트에는 영향이 없다. 계획된 재시작은 D10의 순서로 막는다. 런북에 정리 SQL을 두고, 자동 정리는 백엔드 코드가 필요하므로 별도 change로 제안한다.
- [Mac 본체의 디스크·메모리는 관측되지 않음] → Docker 디스크 한도를 여유 공간보다 작게 두고, Mac이 멈추면 "Up / replicas" 알림이 잡는다.
- [Docker Desktop이나 macOS 업데이트가 Swarm을 깨뜨릴 수 있음] → 자동 업데이트를 끄고, 업데이트 전 백업을 확인한다. Swarm을 다시 만들어도 이름을 고정한 볼륨은 남는다.
- [쿠키 범위가 `nomat.live` 전체로 넓어짐] → HttpOnly를 유지하고 신뢰하는 서비스만 이 도메인에 둔다.
- [Cloudflare가 TLS를 종료해 트래픽을 볼 수 있음] → CloudFront도 같은 위치에 있었으므로 새로 생기는 위험은 아니다.
- [전환 후 되돌리면 그 사이의 쓰기를 옮겨야 함] → 되돌리기 절차에 맥 미니 덤프를 EC2로 복원하는 단계를 넣는다.
- [Tailscale 무료 플랜은 비상업용] → 수익화하면 유료 플랜으로 바꾼다. 사용자 트래픽은 Tailscale을 지나지 않는다.

## Review Focus

- RF1: 이전 배포가 `rollback_completed`로 끝난 뒤 spring-app이 바뀌지 않는 인프라 배포를 실행 → 과거 상태 때문에 실패로 판정하지 않고 성공해야 한다
- RF2: 배포 키로 커밋 SHA가 아닌 문자열(`latest`, `; rm -rf ~`, 여러 인자)을 보냄 → 아무 명령도 실행하지 않고 실패해야 한다
- RF3: 백업 시각에 꺼져 있던 서버가 낮에 켜지고, 이어서 매시간 스크립트가 실행됨 → 그날 백업이 정확히 한 번 만들어져야 한다
- RF4: `.env` 값에 공백, `$`, `#`, 작은따옴표가 아닌 특수문자가 들어 있음 → 값이 변형되지 않고 컨테이너에 전달되어야 한다
- RF5: 덤프는 끝났지만 업로드된 파일의 크기가 로컬과 다름 → 성공으로 기록하지 않고 원격의 불완전한 파일을 지워야 한다

## Migration Plan

DB 스키마 변경은 없으므로 새 Flyway 버전도 없다. 작업 브랜치는 `origin/develop`에서 만든다.

1. **서버 준비:** macOS 설정, Docker 자원, Swarm, 네트워크, 운영 폴더, `.env`(D9, D15). EC2 서비스는 계속 돈다.
2. **DNS 이전:** Cloudflare 영역을 만들고 네임서버를 바꾼다(D4). `api.dev`는 계속 CloudFront를 가리켜 서비스에 변화가 없다.
3. **리허설:** 브랜치에서 `workflow_dispatch`로 arm64 이미지를 만든다. EC2에서 온라인 덤프를 떠 맥 미니에 복원하고 두 스택을 띄운 뒤 다시 색인한다. 전환 때와 같은 명령을 쓰고 걸린 시간을 재서 점검 시간을 정한다. `https://api-dev.nomat.live/oauth2/authorization/discord`로 로그인한 뒤 같은 브라우저에서 `/players/me`를 열어 확인한다. 검색, WebSocket 유휴 5분, 재부팅 복구, 백업과 복원, 포트 스캔, 두 워크플로의 `ping` 접속도 확인한다.
4. **전환(점검 시간, 저트래픽 시간대):** 시작 전에 최신 `develop`을 브랜치에 합쳐 이미지를 다시 빌드한다. 준비 기간의 develop 푸시는 계속 EC2에 배포되므로, 합치지 않으면 새 서버의 코드가 복원한 DB 스키마보다 뒤처질 수 있다. 전환이 끝날 때까지 develop에 다른 병합을 하지 않는다.
   1. 두 스택을 내리고 리허설 볼륨 `nomat-db-data`, `nomat-es-data`, `nomat-redis-data`를 지운다. R2의 리허설 백업과 `~/nomat/state/last-backup`도 지운다.
   2. EC2에서 spring-app을 0개로 줄여 쓰기를 멈춘다.
   3. 데이터 스택을 띄우고 최종 덤프를 복원해 검증한 뒤 방 테이블을 비운다(D13).
   4. 맥 미니에서 브랜치 이미지로 앱을 띄워 인덱스를 만들게 하고, `reindex-playlist.sh`를 실행한 뒤 로그인·검색·방 생성을 확인한다. 확인용으로 만든 방은 나가서 지운다.
   5. PR을 develop에 병합한다. 프론트가 새 주소로 배포되고, CI가 새 경로로 맥 미니에 배포한다.
   6. `https://dev.nomat.live`에서 전체 흐름을 확인하고 EC2 두 대를 중지한다. 단, 앱 EC2에 탄력적 IP가 없으면 중지할 때 공인 주소가 바뀌어 CloudFront 오리진과 `EC2_HOST`가 깨지므로, 그 경우 앱 EC2는 spring-app을 0개로 둔 채 켜 둔다.
5. **안정화 14일 뒤** AWS를 정리한다(D14).

되돌리기:
- **4-5 이전 (데이터 손실 없음):**
  1. 데이터 EC2의 MySQL, ES, Redis가 응답하는지 확인한다. 전환 중에 멈추지 않으므로 그대로 떠 있어야 한다.
  2. `docker service scale nomat-back_spring-app=2`를 실행하고 `https://api.dev.nomat.live/info`를 확인한다.
- **4-5 이후 (전환 뒤 쓰기를 함께 옮김):**
  1. EC2를 중지했다면 두 대를 켠다. MySQL과 Redis에는 재시작 정책이 없으므로 데이터 EC2에서 `docker start db redis elasticsearch`를 실행하고 응답을 확인한다. 앱은 셋 모두가 있어야 기동하고, EC2의 앱 스택은 세 번 실패하면 재시작을 포기한다.
  2. 맥 미니의 spring-app을 0개로 줄여 쓰기를 멈추고 덤프한다.
  3. EC2 MySQL의 `nomat` 스키마를 비우고 덤프를 복원해 체크섬을 비교한다. 이어서 방 테이블 4개를 비우고 EC2 Redis를 `FLUSHALL`한다(D13과 같은 이유).
  4. EC2에서 `reindex-playlist.sh`를 실행한다(`DB_CONTAINER=db ES_CONTAINER=elasticsearch`).
  5. EC2의 spring-app을 2개로 올려 `api.dev`를 확인한 뒤 병합 커밋을 되돌린다. 프론트와 워크플로가 옛 구성으로 돌아가고 CI가 amd64 이미지를 EC2에 배포한다.
  6. 사용자는 한 번 더 로그인한다.

되돌리기에 필요한 EC2 시크릿과 `api.dev` 레코드는 AWS 정리 전까지 남겨 둔다.
