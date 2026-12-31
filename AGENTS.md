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

One place holds the deployed version. The daily report and the update use the same place.

- Own chart (a folder in this repository): the place is `appVersion` and `version` in its `Chart.yaml`. Flux deploys the new chart version.
- Third-party chart or manifest (Traefik, Qdrant): the place is the file in the repository `k3s`. Set the version in two fields: the chart version (or the image tag) and the label `app.kubernetes.io/version` in the metadata of the HelmRelease. The folder `watch/<app>/` has the annotation `deployed-in` with the paths of these files (comma separated). The report reads the label from the files and compares it with the upstream version. Do not write a version in the watch file.
- Things that are not charts (Flux, CNPG, Multus, Sealed Secrets, k3s and others): `watch/<app>/Chart.yaml` still has `appVersion` that is set by hand. Move them to `deployed-in` when the file in `k3s` has the label.

Steps:

1. Read the release notes of the new version. Check for breaking changes and for a data migration.
2. Take a backup first for a data store (`just backup create <app>` in `k3s`).
3. Change the version in the place above. Commit and push.
4. Run `just app verify <app> <contexts>` in `k3s` (for example `just app verify traefik hc,rh`). The command checks: the file is pushed, the HelmRelease is Ready, the deployed chart version is the pinned one, every pod is ready and runs an image with the new version, restarts, warnings.
5. The update is finished only when `verify` shows VERIFIED. Fix the cause and run it again when it shows FAILED. A `hostPort` or a volume can block a rolling update: set the update strategy of the chart.

The CI job reads `k3s` with a read-only deploy key (secret `K3S_DEPLOY_KEY`, key "helm-charts CI (read only)" in the repository `k3s`). A watch with `deployed-in` and no files gives an error in the daily message.

Sources of `version-source`: `github-release`, `github-sha`, `dockerhub-tags`, `dockerhub-tags-pattern`, `dockerhub-dev`, `ghcr-tags`, `ghcr-tags-build`, `pypi`.

Not tracked on purpose: the apps of the owner (`shamon`, `shatore`, `shamess`, `cv`, `hub`, `dalnoboy`, `shkafnik`, `vintage`, the images `redmine-mcp`, `jira-redmine-proxy`, `mcp-key-guard`), the charts that Flux updates by itself (`agentgateway`: range `>=1.8.1 <2.0.0` since 2026-12-31, `vmagent`, `victoria-metrics-k8s-stack`: the version range `>=0.1.0`), and base images such as `nginx:alpine`, `python`, `socat`, `postgres:16-alpine`. The timemachine image has the tag `smb` only. The charts `ntfy`, `uptime-kuma` and `qdrant-mcp` are not deployed (`silent`).

The daily Signal message has two parts: charts updated automatically, and charts with a new version in `notify` mode.

### Chart Conventions

- Image tags default to `Chart.AppVersion` (set via `image.tag | default .Chart.AppVersion`)
- Secrets are referenced via `existingSecret` — charts never create secrets directly
- Persistence supports both `hostPath` and PVC modes
- Jellyfin chart includes a `db-init-job` for PostgreSQL schema initialization
- ESPHome uses `hostNetwork: true` for mDNS device discovery
