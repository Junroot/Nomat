# Spec Delta

## MODIFIED Requirements

### Requirement: 메트릭 endpoint는 전용 관리 포트에서만 제공되고 공개 ingress로 노출되지 않음

시스템은 운영(dev) 환경에서 actuator를 전용 관리 포트(`management.server.port`)로 분리하고, `prometheus` endpoint를 **공개 ingress(nginx)로 프록시하지 않아야**(MUST NOT) 한다. `prometheus`는 내부 네트워크의 Alloy만 접근 가능해야 한다.

#### Scenario: dev 프로파일에서 관리 포트 분리
- **WHEN** dev 프로파일의 `application.yml` 관리 설정을 검사
- **THEN** `management.server.port`가 메인 서버 포트(8080)와 다른 전용 포트로 설정되어 있어야 한다
- **AND** `local`/`test` 프로파일에는 관리 포트 분리가 적용되지 않아야 한다 (기존 테스트·로컬 동작 보존)

#### Scenario: 공개 도메인에서 prometheus 도달 불가
- **WHEN** 외부 클라이언트가 `GET https://api-dev.nomat.live/prometheus`를 호출
- **THEN** nginx가 해당 경로를 백엔드로 프록시하지 않으므로 메트릭 본문이 반환되지 않아야 한다 (404 또는 차단)

#### Scenario: nginx가 prometheus를 reverse proxy하지 않음
- **WHEN** `infra/app/nginx.conf`를 검사
- **THEN** `prometheus` 경로를 백엔드로 프록시하는 `location` 블록이 존재하지 않아야 한다 (공개 actuator는 `/info`만 관리 포트로 allow-list, `/health`도 미프록시)

### Requirement: Alloy가 spring-app을 replica별로 scrape하여 Mimir로 송신

시스템은 Grafana Alloy가 `spring-app`의 각 replica를 개별 타깃으로 scrape하여 Grafana Cloud Mimir로 remote_write해야(SHALL) 한다. 두 replica의 메트릭은 서로 다른 `instance` 라벨로 식별 가능해야 하며, scrape는 VIP 라운드로빈으로 섞이지 않아야 한다.

#### Scenario: Alloy가 backend 네트워크에서 replica를 열거
- **WHEN** `infra/app/compose.yml`의 `alloy` 서비스 `networks`를 검사
- **THEN** `backend` 네트워크가 포함되어 있어야 한다 (scrape 도달을 위한 격벽 부분 개방)
- **AND** `alloy-config.alloy`에 `discovery.docker` 기반으로 `nomat-back_spring-app` 컨테이너만 선택하는 relabel이 정의되어 있어야 한다

#### Scenario: replica별 instance 라벨
- **WHEN** 운영자가 Grafana Cloud에서 `jvm_memory_used_bytes{node="mac-mini"}`를 조회
- **THEN** 두 replica가 서로 다른 `instance` 라벨 값으로 각각 조회되어야 한다 (단일 시계열로 합쳐지지 않음)

#### Scenario: 앱 메트릭이 Mimir로 송신됨
- **WHEN** `alloy-config.alloy`를 검사
- **THEN** `prometheus.scrape`가 `spring-app` replica를 대상으로 정의되고, `prometheus.remote_write`(`${GRAFANA_CLOUD_MIMIR_URL}`)로 forward되어야 한다
