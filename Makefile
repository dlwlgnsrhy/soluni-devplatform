# 이 파일은 소유자의 지시에 따라 AI 에이전트가 작성했습니다.
# 로컬 개발 플랫폼(k3d)을 조작하고 측정하기 위한 Makefile입니다.

SHELL := /usr/bin/env bash

# 기본 kubectl 대상은 다른 세션도 쓰므로 바꾸지 않고, 이 클러스터를 이름으로 지정합니다.
KCTX ?= k3d-soluni-dev
KUBECTL := kubectl --context $(KCTX)

# 트랙 생성 시 기본 리소스 값입니다.
CPU ?= 2
MEM ?= 3Gi

# 테스트 서버 Job 실행 시 기본 파라미터입니다.
TRACK ?= career
JOB_NAME ?= $(TRACK)-test-server
IMAGE ?= alpine:3.20
SERVER_CMD ?= sleep 60
TEST_CMD ?= echo test-ok

.PHONY: up down track job measure

# 로컬 k3d 클러스터를 만들고 career 파일럿 네임스페이스를 적용합니다.
up:
	k3d cluster create --config cluster/k3d.yaml
	$(KUBECTL) apply -f tracks/career/namespace.yaml

# 로컬 k3d 클러스터를 삭제합니다.
down:
	k3d cluster delete --config cluster/k3d.yaml

# 템플릿으로 새 트랙 네임스페이스 파일을 만들고 클러스터에 적용합니다.
# 사용 예: make track TRACK=bids CPU=2 MEM=3Gi
track:
	@if [ -z "$(TRACK)" ] || [ "$(TRACK)" = "career" ]; then \
		echo "새 트랙 이름을 TRACK=<이름>으로 지정하세요. (예: make track TRACK=bids)"; \
		exit 1; \
	fi
	mkdir -p tracks/$(TRACK)
	TRACK=$(TRACK) CPU=$(CPU) MEM=$(MEM) envsubst '$${TRACK} $${CPU} $${MEM}' \
		< tracks/_template/namespace.yaml \
		> tracks/$(TRACK)/namespace.yaml
	$(KUBECTL) apply -f tracks/$(TRACK)/namespace.yaml

# 테스트 서버와 테스트 명령을 한 파드에서 돌리는 Job을 실행합니다.
# 사용 예: make job TRACK=career JOB_NAME=career-e2e IMAGE=node:20-alpine SERVER_CMD="npm run dev" TEST_CMD="npm test"
job:
	TRACK=$(TRACK) JOB_NAME=$(JOB_NAME) IMAGE="$(IMAGE)" SERVER_CMD="$(SERVER_CMD)" TEST_CMD="$(TEST_CMD)" \
		envsubst '$${TRACK} $${JOB_NAME} $${IMAGE} $${SERVER_CMD} $${TEST_CMD}' \
		< jobs/test-server-job.yaml \
		| $(KUBECTL) apply -f -

# Mac의 프로세스, 포트, CPU, Docker/k3d VM 메모리를 읽기 전용으로 측정합니다.
measure:
	bash scripts/measure.sh
