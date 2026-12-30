# Spec Delta

## ADDED Requirements

### Requirement: 한 서버의 로그는 한 번만 수집되고 앱과 데이터 서비스가 구분된다
시스템은 앱과 데이터 서비스가 같은 서버에서 돌더라도 각 로그 라인을 Loki에 한 번만 송신해야(MUST) 한다. 로그의 `app` 라벨은 앱 스택이면 `nomat-back`, 데이터 스택이면 `nomat-data`여야(MUST) 한다.

#### Scenario: 중복 수집 없음
- **WHEN** spring-app이 고유한 `requestId`가 담긴 로그 라인 하나를 출력
- **THEN** Loki에서 그 `requestId`와 메시지로 조회한 결과가 정확히 한 건이어야 한다

#### Scenario: 데이터 서비스 로그 구분
- **WHEN** LogQL 쿼리 `{app="nomat-data"}`를 실행
- **THEN** MySQL, Elasticsearch, Redis 컨테이너의 로그만 반환되어야 한다

## MODIFIED Requirements

### Requirement: 로그·메트릭 송신은 Grafana Alloy 단일 에이전트가 담당

시스템은 백엔드 애플리케이션과 인프라 컴포넌트의 로그·메트릭을 **Grafana Alloy** 단일 에이전트가 수집·송신해야(MUST) 한다. 백엔드 애플리케이션 코드는 외부 logging/monitoring backend에 직접 push하지 않아야 한다 (HTTP·TCP 직접 송신 금지).

#### Scenario: 백엔드 컨테이너의 stdout 로그가 Alloy를 통해 Loki로 수집
- **WHEN** spring-app 컨테이너가 로그 라인을 stdout에 출력
- **AND** Alloy 에이전트가 동일 노드에서 Docker socket을 통해 컨테이너 stdout을 tail
- **THEN** 해당 로그 라인이 Grafana Cloud Loki에 전송되어 LogQL `{app="nomat-back"}` 쿼리로 조회 가능해야 한다

#### Scenario: node-exporter 메트릭이 Alloy를 통해 Mimir로 송신
- **WHEN** Alloy가 동일 노드의 `node-exporter:9100`을 주기적으로 scrape
- **THEN** 수집된 메트릭이 Grafana Cloud Mimir에 remote_write되어 `node_cpu_seconds_total{node="mac-mini"}` 쿼리로 조회 가능해야 한다

#### Scenario: 백엔드 코드에 logging backend 직접 송신 코드 없음
- **WHEN** `back/src/main/resources/logback-spring.xml`, `logback-access-dev.xml`을 검사
- **THEN** `LogstashTcpSocketAppender`, `LokiAppender`(loki4j), 기타 외부 backend에 직접 HTTP/TCP push하는 appender가 존재하지 않아야 한다 (`ConsoleAppender` 또는 동등한 stdout 출력 appender만 사용)

### Requirement: 운영 모니터링 UI는 Grafana Cloud Grafana로 단일화

시스템은 운영자가 로그·메트릭·대시보드·알림을 **Grafana Cloud의 Grafana UI**에서 일괄 조회·관리하도록 해야(MUST) 한다. self-hosted Kibana, self-hosted Grafana 컨테이너는 운영에서 사용하지 않아야 한다.

#### Scenario: self-hosted Kibana 컨테이너 부재
- **WHEN** 맥 미니에서 `docker service ls`를 실행
- **THEN** 출력에 `kibana` 서비스가 존재하지 않아야 한다

#### Scenario: self-hosted Grafana 컨테이너 부재
- **WHEN** 맥 미니에서 `docker service ls`를 실행
- **THEN** 출력에 `grafana` 서비스가 존재하지 않아야 한다

#### Scenario: Grafana Cloud에서 로그·메트릭 조회 가능
- **WHEN** 운영자가 Grafana Cloud 콘솔의 Explore 패널에 접속
- **AND** Loki datasource 선택 후 `{app="nomat-back"}` 쿼리 실행
- **THEN** 최근 dev 환경 로그가 표시되어야 한다
- **WHEN** Mimir(Prometheus) datasource 선택 후 `node_cpu_seconds_total` 쿼리 실행
- **THEN** 최근 dev 환경 노드 메트릭이 표시되어야 한다

### Requirement: 메트릭 송신은 self-hosted Prometheus 없이 Alloy → Mimir로 직접 push

시스템은 메트릭을 **Alloy가 직접 scrape + Mimir remote_write**하도록 해야(MUST) 한다. self-hosted Prometheus 서버와 커스텀 Prometheus 이미지 빌드는 운영에서 사용하지 않아야 한다.

#### Scenario: self-hosted Prometheus 컨테이너 부재
- **WHEN** 맥 미니에서 `docker service ls`를 실행
- **THEN** 출력에 `prometheus` 서비스가 존재하지 않아야 한다

#### Scenario: 커스텀 Prometheus 이미지 빌드 단계 부재
- **WHEN** 저장소 루트에서 `infra/prometheus/` 디렉토리 존재 여부를 확인
- **THEN** 해당 디렉토리가 존재하지 않아야 한다 (`Dockerfile`, `entrypoint.sh` 모두 제거)

#### Scenario: Alloy가 node-exporter를 직접 scrape
- **WHEN** `infra/app/alloy-config.alloy`를 검사
- **THEN** `prometheus.scrape` 컴포넌트가 동일 노드의 `node-exporter:9100`을 대상으로 정의되어 있어야 한다
- **AND** `prometheus.remote_write` 컴포넌트가 `${GRAFANA_CLOUD_MIMIR_URL}`을 endpoint로 정의해야 한다

### Requirement: Elasticsearch 로그 인덱스 의존 제거

시스템은 더 이상 로그를 Elasticsearch에 저장하지 않아야(MUST NOT) 한다. Elasticsearch는 플레이리스트 검색 책임만 보유하며, Logstash 파이프라인 + `logstash-*` 인덱스는 운영에서 제거되어야 한다.

#### Scenario: Logstash 컨테이너 부재
- **WHEN** 맥 미니에서 `docker service ls`를 실행
- **THEN** 출력에 `logstash` 서비스가 존재하지 않아야 한다

#### Scenario: Logstash 설정 파일 부재
- **WHEN** `infra/data/` 디렉토리를 검사
- **THEN** `logstash-pipeline.conf`, `logstash-config.yml`이 존재하지 않아야 한다

#### Scenario: Elasticsearch는 검색용으로 유지
- **WHEN** 맥 미니에서 `docker service ls`를 실행
- **THEN** `elasticsearch` 서비스는 그대로 존재해야 한다 (Nori 한국어 분석기 포함, `PlaylistDocument` 검색 책임 유지)
