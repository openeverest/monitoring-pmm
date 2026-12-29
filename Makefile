## Location to install dependencies to
LOCALBIN ?= $(shell pwd)/bin
$(LOCALBIN):
	mkdir -p $(LOCALBIN)

# CONTAINER_TOOL defines the container tool to be used for building images.
CONTAINER_TOOL ?= docker

# Image URL to use for all building/pushing image targets
IMG ?= ghcr.io/openeverest/monitoring-pmm-dev:latest

# Split IMG into repository and tag for Helm values
_IMG_REPO = $(firstword $(subst :, ,$(IMG)))
_IMG_TAG  = $(lastword $(subst :, ,$(IMG)))

# CRDs of the openeverest core version pinned in go.mod, for the integration
# tests.
OPENEVEREST_MODULE = github.com/openeverest/openeverest/api/v2
OPENEVEREST_CRDS = $$(go list -m -f '{{.Dir}}' $(OPENEVEREST_MODULE))/crds

# pmm-client image and version the integration tests install the class with
AGENT_IMAGE ?= percona/pmm-client:3.8.0
AGENT_VERSION ?= 3.8.0

# Helm chart directory
CHART_DIR ?= charts/monitoring-pmm

# The pmm contract module. The chart's MonitoringClass publishes the parameter
# schemas generated from its Go types.
API_DIR ?= api
API_SCHEMAS = destination-parameters instance-parameters

# Namespace the extension is installed into
NAMESPACE ?= openeverest-system

# k3d cluster used by the integration tests
K3D_CLUSTER_NAME ?= monitoring-pmm-test

GOLANGCI_LINT_VERSION ?= v2.14.0

CONTROLLER_TOOLS_VERSION ?= v0.18.0
CONTROLLER_GEN ?= $(LOCALBIN)/controller-gen-$(CONTROLLER_TOOLS_VERSION)

YQ_VERSION ?= v4.44.6
YQ ?= $(LOCALBIN)/yq-$(YQ_VERSION)

.PHONY: help
help: ## Display this help.
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_0-9-]+:.*?##/ { printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

##@ Development

.PHONY: lint
lint: ## Run golangci-lint on the controller and the contract module.
	go run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION) run ./...
	cd $(API_DIR) && go run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION) run ./...

.PHONY: test-unit
test-unit: ## Run Go unit tests of the controller and the contract module.
	go test -race -coverprofile=coverage.out ./...
	cd $(API_DIR) && go test -race -coverprofile=coverage.out ./...

.PHONY: run
run: ## Run the controller against the current kubeconfig.
	go run ./cmd/controller

##@ Code Generation

.PHONY: manifests
manifests: controller-gen ## Generate the ClusterRole from kubebuilder RBAC markers.
	$(CONTROLLER_GEN) rbac:roleName=monitoring-pmm paths="./..." output:rbac:dir=config/rbac

.PHONY: helm-sync-rbac
helm-sync-rbac: yq ## Sync the generated RBAC rules into the Helm chart.
	@$(YQ) '.rules' config/rbac/role.yaml > $(CHART_DIR)/generated/rbac-rules.yaml

.PHONY: generate-api
generate-api: ## Generate the contract's parameter schemas from its Go types and sync them into the chart.
	cd $(API_DIR) && go generate ./...
	@for s in $(API_SCHEMAS); do \
		cp $(API_DIR)/zz_generated.$$s.yaml $(CHART_DIR)/generated/$$s-schema.yaml; \
	done

.PHONY: stamp
stamp: ## Stamp the chart with the contract version of the OpenEverest core in go.mod.
	go tool classgen stamp --chart-dir $(CHART_DIR)

.PHONY: generate
generate: manifests helm-sync-rbac generate-api stamp ## Run all code generation.

# What make generate writes.
GENERATED = config/ $(API_DIR)/ $(CHART_DIR)/generated/ $(CHART_DIR)/Chart.yaml \
	$(CHART_DIR)/templates/_openeverest_contract.tpl

.PHONY: verify
verify: ## Verify that generated files and the chart's stamp are up-to-date (for CI).
	@$(MAKE) generate
	@if [ -z "$$(git status --porcelain -- $(GENERATED))" ]; then \
		echo "Generated files are up-to-date."; \
	else \
		echo "ERROR: Generated files are out of date. Run 'make generate' and commit the changes."; \
		git status --short -- $(GENERATED); \
		git diff -- $(GENERATED); \
		exit 1; \
	fi
	go tool classgen verify --chart-dir $(CHART_DIR)

##@ Build

.PHONY: build
build: $(LOCALBIN) ## Build the controller binary.
	CGO_ENABLED=0 go build -o $(LOCALBIN)/controller ./cmd/controller

.PHONY: docker-build
docker-build: ## Build the controller image.
	$(CONTAINER_TOOL) build -t $(IMG) .

.PHONY: docker-push
docker-push: ## Push the controller image.
	$(CONTAINER_TOOL) push $(IMG)

##@ Helm

.PHONY: helm-lint
helm-lint: ## Lint the chart.
	helm lint $(CHART_DIR)

.PHONY: helm-template
helm-template: ## Render the chart locally.
	helm template monitoring-pmm $(CHART_DIR) -n $(NAMESPACE)

##@ Integration tests

.PHONY: k3d-cluster-up
k3d-cluster-up: ## Create the k3d cluster for the integration tests.
	k3d cluster create $(K3D_CLUSTER_NAME) --wait --no-lb \
		--k3s-arg '--disable=traefik,metrics-server,servicelb@server:*'

.PHONY: k3d-cluster-down
k3d-cluster-down: ## Delete the k3d cluster.
	k3d cluster delete $(K3D_CLUSTER_NAME)

.PHONY: load-image
load-image: ## Import IMG into the k3d cluster.
	k3d image import $(IMG) -c $(K3D_CLUSTER_NAME)

.PHONY: install-crds
install-crds: ## Install the OpenEverest CRDs of the core version pinned in go.mod.
	go mod download $(OPENEVEREST_MODULE)
	@# The kustomization in the crds directory lists the CRDs; kubectl wait has
	@# no -k, so it reads them from kubectl kustomize.
	kubectl apply --server-side -k $(OPENEVEREST_CRDS)
	kubectl kustomize $(OPENEVEREST_CRDS) | kubectl wait --for=condition=Established --timeout=60s -f -

.PHONY: deploy-ci
deploy-ci: ## Install the chart with IMG (already imported into k3d).
	kubectl create namespace $(NAMESPACE) --dry-run=client -o yaml | kubectl apply -f -
	kubectl label --overwrite namespace $(NAMESPACE) pod-security.kubernetes.io/enforce=restricted
	helm upgrade --install monitoring-pmm $(CHART_DIR) \
		--namespace $(NAMESPACE) \
		--set image.repository=$(_IMG_REPO) \
		--set image.tag=$(_IMG_TAG) \
		--set image.pullPolicy=Never \
		--set class.agentImage=$(AGENT_IMAGE) \
		--set class.agentVersion=$(AGENT_VERSION) \
		--wait --timeout 2m

.PHONY: test-integration
test-integration: ## Run the chainsaw integration tests against the current cluster.
	chainsaw test --config ./test/integration/.chainsaw.yaml ./test/integration

##@ Tool Dependencies

.PHONY: controller-gen
controller-gen: $(CONTROLLER_GEN) ## Install controller-gen.
$(CONTROLLER_GEN): $(LOCALBIN)
	$(call go-install-tool,$(CONTROLLER_GEN),sigs.k8s.io/controller-tools/cmd/controller-gen,$(CONTROLLER_TOOLS_VERSION))

.PHONY: yq
yq: $(YQ) ## Install yq.
$(YQ): $(LOCALBIN)
	$(call go-install-tool,$(YQ),github.com/mikefarah/yq/v4,$(YQ_VERSION))

# go-install-tool will 'go install' any package with custom target and target name.
define go-install-tool
@[ -f $(1) ] || { \
set -e; \
package=$(2)@$(3); \
echo "Installing $${package}"; \
GOBIN=$(LOCALBIN) go install $${package}; \
mv -f $$(echo "$(1)" | sed "s/-$(3)$$//") $(1); \
}
endef
