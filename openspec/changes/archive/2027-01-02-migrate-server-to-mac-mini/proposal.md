# Proposal

## Why

백엔드와 데이터 서비스가 AWS EC2 2대에서 돌고 있어, 저트래픽 dev 서비스치고 고정비가 크다. 이미 보유한 맥 미니(Apple M6, 32GB)로 서버를 옮겨 인프라 고정비를 사실상 0으로 줄인다.

## What Changes

- 앱 노드(spring-app, nginx, 관측 에이전트)와 데이터 노드(MySQL, Elasticsearch, Redis)를 **맥 미니 한 대**로 합친다.
- 공개 진입 경로를 Route53 → CloudFront → EC2에서 **Cloudflare DNS → Cloudflare Tunnel → 맥 미니**로 바꾼다. 집 공유기의 포트는 열지 않는다.
- **BREAKING** 공개 API 주소가 `https://api.dev.nomat.live`에서 `https://api-dev.nomat.live`로 바뀐다. Cloudflare 무료 인증서가 2단계 서브도메인을 지원하지 않기 때문이다. 프론트 주소 `https://dev.nomat.live`는 그대로다.
- **BREAKING** 로그인 쿠키의 도메인이 `dev.nomat.live`에서 `nomat.live`로 넓어진다. 기존 사용자는 한 번 다시 로그인해야 한다.
- 백엔드 이미지를 `linux/arm64`로 빌드한다.
- CI가 EC2 대신 Tailscale 사설망을 거쳐 맥 미니에 SSH로 배포한다. 두 워크플로에 복제된 배포 스크립트를 하나로 합치고, 인프라 배포가 앱 버전을 `latest`로 바꾸던 문제를 함께 고친다.
- 정전이나 재부팅 뒤 사람의 개입 없이 서비스가 다시 뜨게 한다(FileVault 해제, 자동 로그인, 재시작 정책 정비).
- MySQL을 매일 백업해 맥 미니 밖(Cloudflare R2)에도 보관하고, 백업이 끊기면 알린다. EC2 시절에는 저장소에 정의된 백업이 없었다.
- 관측 에이전트를 노드 2개분에서 1개로 합치고, 노드 라벨과 알림 규칙을 단일 노드에 맞춘다. 터널 단절과 백업 지연 알림을 추가한다.
- 기존 MySQL 데이터를 옮기고 검색 인덱스는 그 데이터로 다시 만든다. 진행 중인 방·게임 상태(Redis 전체, MySQL의 방 테이블)는 옮기지 않는다. 전환 중 점검 시간이 있다.
- 안정화 기간 뒤 사용자 승인을 받아 AWS 리소스를 삭제한다.

## Capabilities

### New Capabilities
- `server-hosting`: 서버가 어디서 어떻게 공개되고, 재부팅·정전 뒤 어떻게 스스로 복구되며, 어떤 포트도 직접 노출하지 않는지를 정의한다.
- `server-deployment`: develop 푸시가 서버에 안전하게 반영되는 배포 계약(접속 경로, 이미지 버전, 수렴 판정)을 정의한다.
- `database-backup`: MySQL 백업의 주기, 외부 보관, 복원 가능성, 실패 감지를 정의한다.

### Modified Capabilities
- `deployed-version-info`: 공개 `/info` 주소가 바뀐다.
- `application-metrics`: 공개 주소와 앱 메트릭의 `node` 라벨 값이 바뀐다.
- `redis-pubsub-health`: `/health` 비공개를 확인하는 공개 주소가 바뀐다.
- `observability-pipeline`: 두 노드 기준 수집이 단일 노드 기준으로 바뀌고, 데이터 서비스가 Swarm 스택이 된다.
- `observability-alerting`: 노드 디스크 알림이 단일 노드 라벨을 쓰고, 터널 단절과 백업 지연 알림이 추가된다.

## Impact

- **infra**: `infra/app/`(compose, nginx, Alloy, 배포 스크립트), `infra/data/`(compose를 Swarm 스택으로 전환, Alloy 설정 제거), 백업 스크립트, `infra/grafana/` 스냅샷, `infra/CLAUDE.md`, 전환 런북
- **back**: `application.yml` dev 프로파일의 Discord 리다이렉트 URI와 `jwt.domain`. 도메인 모듈(playlist/room/player/favoriteplaylist)과 헥사고날 계층(in/out/application)의 코드는 바뀌지 않고, 로그인 쿠키를 내리는 `infrastructure/security`의 설정값만 바뀐다. auth 모듈의 토큰 형식은 그대로다.
- **front**: `.env.development`의 API 주소, `front/CLAUDE.md`
- **CI**: `back-push-develop.yml`, `infra-push-develop.yml`, GitHub Secrets
- **외부 시스템**: Cloudflare(DNS, Tunnel, R2), Tailscale(CI 접속), Discord 개발자 포털(리다이렉트 URI), 도메인 네임서버, Docker Hub, Grafana Cloud, AWS(최종 삭제)
- **DB 스키마**: 변경 없음. 데이터 전체를 같은 버전(8.0.39)으로 이전한다.
- **ES 매핑**: 변경 없음. `playlist-v2` 인덱스는 새 서버에서 MySQL 데이터로 다시 만든다.
- **Redis 키**: 변경 없음. 데이터는 이전하지 않는다.
- **Kafka 토픽**: 해당 없음(사용하지 않음).
