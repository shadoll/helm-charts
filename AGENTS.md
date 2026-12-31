# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

This is a collection of Helm charts for self-hosted applications on Kubernetes, designed for use with FluxCD GitOps. Charts: **jellyfin** (media server + PostgreSQL), **home-assistant** (home automation + PostgreSQL), **esphome** (IoT device dashboard).

## Common Commands

```bash
# Lint a chart
helm lint ./jellyfin

# Template a chart (render without installing)
helm template my-release ./jellyfin -f my-values.yaml

# Install/upgrade a chart
helm install <release> ./<chart> -f my-values.yaml
helm upgrade <release> ./<chart> -f my-values.yaml

# Run the automated version update script (checks upstream for new image tags)
./scripts/update-charts.sh
```

## Architecture

Each chart follows the same structure: `Chart.yaml`, `values.yaml`, and `templates/` (deployment, service, ingress, plus chart-specific resources like PVCs or init jobs).

### Automated Version Updates

Charts use custom `Chart.yaml` annotations to enable automated upstream version tracking:
- `version-source`: specifies where to check (e.g., `github-release:jellyfin/jellyfin` or `dockerhub-tags:...`)
- `version-pattern`: sed pattern to clean the fetched tag (e.g., strip `v` prefix)

`scripts/update-charts.sh` iterates all charts, fetches the latest upstream version, and bumps `appVersion` and `version` (patch increment) in `Chart.yaml` when an update is found. This runs daily via GitHub Actions (`.github/workflows/update-charts.yml`) and optionally sends Signal notifications on updates.

Each chart has an update mode, set by the annotation `update-mode` in `Chart.yaml`:
- `auto` (default): the script changes `appVersion` and `version`, and Flux deploys the new version. Use it for stable projects.
- `notify`: the script does not change the chart. It reports the new version, with the release date when the source gives it, and the version that the chart has. The report repeats each day until `appVersion` is updated by hand. Use it for projects that can break at an update.

- `silent`: the script changes the chart like `auto`, but sends no report. Use it for charts that are not deployed (the chart stays fresh).

Rule: databases and data stores (MariaDB, Redis, Postgres, Qdrant, Garage, Jellyfin) use `notify`, in every cluster.

Exception: `postgres-mcp` (an MCP server for Postgres, not a data store) uses `auto`, by decision of the owner. Its readiness probe shows a version that does not open the port.

The chart `wgdashboard` (VPN web interface) also uses `notify`: it is a network service that runs commands as root, and an update can break the VPN.

The folder `watch/` holds version watches: a `Chart.yaml` with the annotations only, for things that are not charts of this repository (for example the image that a cluster manifest pins). Set `appVersion` there by hand to the deployed version.

#### Update procedure for `notify` apps and watches

The deployed version is set in `k3s` (the HelmRelease, the manifest or the image tag). The report reads only `appVersion` in this repository. The two places must show the same version after each update. Use these steps:

1. Read the release notes of the new version. Check for breaking changes and for a data migration.
2. Take a backup first for a data store (see `just backup create <app>` in `k3s`).
3. In `k3s`, change the pinned version: the chart version (and the image tag, if the values set it) in the `helmrelease.yaml`, or the tag in the manifest. Commit and push. Flux deploys it.
4. Wait until the rollout ends. Check the pods, the HelmRelease state and the service. A `hostPort` or a volume can block a rolling update. Set the update strategy of the chart if needed.
5. In the same task, set `appVersion` in `watch/<app>/Chart.yaml` (or in `<app>/Chart.yaml` for a chart of this repository) to the deployed version. `git pull --rebase`, commit and push. The bot also commits here each day.
6. Do not finish the task before step 5. A missing step 5 gives a false report: the app stays in the daily message after the update.

The watch folder names the place of the deployed version in its `description`. Known places: AgentGateway `clusters/hc/mcp/agentgateway/helmrelease.yaml`; Qdrant `clusters/hc/apps/qdrant/helmrelease.yaml`; Traefik `clusters/hc/traefik/helmrelease.yaml` and `clusters/rh/traefik/helmrelease.yaml` (the chart version differs from the Traefik version; set both clusters).

Sources of `version-source`: `github-release`, `github-sha`, `dockerhub-tags`, `dockerhub-tags-pattern`, `dockerhub-dev`, `ghcr-tags`, `ghcr-tags-build`, `pypi`.

Not tracked on purpose: the apps of the owner (`shamon`, `shatore`, `shamess`, `cv`, `hub`, `dalnoboy`, `shkafnik`, `vintage`, the images `redmine-mcp`, `jira-redmine-proxy`, `mcp-key-guard`), the charts that Flux updates by itself (`vmagent`, `victoria-metrics-k8s-stack`: the version range `>=0.1.0`), and base images such as `nginx:alpine`, `python`, `socat`, `postgres:16-alpine`. The timemachine image has the tag `smb` only. The charts `ntfy`, `uptime-kuma` and `qdrant-mcp` are not deployed (`silent`).

The daily Signal message has two parts: charts updated automatically, and charts with a new version in `notify` mode.

### Chart Conventions

- Image tags default to `Chart.AppVersion` (set via `image.tag | default .Chart.AppVersion`)
- Secrets are referenced via `existingSecret` — charts never create secrets directly
- Persistence supports both `hostPath` and PVC modes
- Jellyfin chart includes a `db-init-job` for PostgreSQL schema initialization
- ESPHome uses `hostNetwork: true` for mDNS device discovery
