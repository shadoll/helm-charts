#!/usr/bin/env bash
# scripts/update-charts.sh
# Checks for upstream image updates and bumps Helm chart versions automatically.

# Repository Root
REPO_ROOT=$(git rev-parse --show-toplevel)
UPDATES_FOUND=""
PENDING_FOUND=""
SILENT_FOUND=""
ERRORS_FOUND=""

# Authenticate GitHub API calls when a token is available to avoid the 60/hr
# unauthenticated rate limit (shared across all Actions runners on the same IP).
GITHUB_AUTH_HEADER=()
# Locally, fall back to the gh CLI token when GITHUB_TOKEN is not exported.
if [ -z "$GITHUB_TOKEN" ] && command -v gh >/dev/null 2>&1; then
    GITHUB_TOKEN=$(gh auth token 2>/dev/null || true)
fi
if [ -n "$GITHUB_TOKEN" ]; then
    GITHUB_AUTH_HEADER=(-H "Authorization: Bearer $GITHUB_TOKEN")
    # An invalid token makes every API call return 401; drop it rather than fail all charts.
    if [ "$(curl -s -o /dev/null -w '%{http_code}' "${GITHUB_AUTH_HEADER[@]}" https://api.github.com/rate_limit)" = "401" ]; then
        echo "Warning: GITHUB_TOKEN is invalid (401), using unauthenticated GitHub API." >&2
        GITHUB_AUTH_HEADER=()
    fi
fi

# List all tags of a ghcr.io repository. The registry returns a page at a time (at most 1000 tags),
# so follow the Link header until there is no next page.
ghcr_all_tags() {
    local repo=$1
    local token=$2
    local url="https://ghcr.io/v2/${repo}/tags/list?n=1000"
    local headers body next
    while [ -n "$url" ]; do
        headers=$(mktemp)
        body=$(curl -s -D "$headers" -H "Authorization: Bearer $token" "$url")
        echo "$body" | jq -r '.tags[]? // empty'
        next=$(grep -i '^link:' "$headers" | sed -E 's/^[Ll]ink: *<([^>]*)>.*/\1/' | tr -d '\r')
        rm -f "$headers"
        case "$next" in
            "") url="" ;;
            http*) url="$next" ;;
            *) url="https://ghcr.io$next" ;;
        esac
    done
}

# Fetch latest version from different sources
fetch_latest() {
    local source_type=$1
    local source_data=$2
    local version=""

    case "$source_type" in
        "github-release")
            version=$(curl -sL "${GITHUB_AUTH_HEADER[@]}" "https://api.github.com/repos/$source_data/releases/latest" | jq -r '.tag_name // empty')
            ;;
        "pypi")
            version=$(curl -s "https://pypi.org/pypi/$source_data/json" | jq -r '.info.version // empty')
            ;;
        "github-sha")
            local repo="${source_data%%:*}"
            local branch="${source_data#*:}"
            if [ "$branch" = "$source_data" ]; then
                branch=$(curl -sL "${GITHUB_AUTH_HEADER[@]}" "https://api.github.com/repos/$repo" | jq -r '.default_branch // "main"')
            fi
            version=$(curl -sL "${GITHUB_AUTH_HEADER[@]}" "https://api.github.com/repos/$repo/commits/$branch" | jq -r '.sha // empty' | cut -c1-7)
            ;;
        "dockerhub-tags")
            version=$(curl -s "https://registry.hub.docker.com/v2/repositories/$source_data/tags?page_size=100" | jq -r '.results[].name' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V -r | head -1)
            ;;
        "dockerhub-tags-pattern")
            local repo="${source_data%%:*}"
            local pattern="${source_data#*:}"
            version=$(curl -s "https://registry.hub.docker.com/v2/repositories/$repo/tags?page_size=100" | jq -r '.results[].name' | grep -E "$pattern" | sort -V -r | head -1)
            ;;
        "dockerhub-dev")
            local repo="${source_data%%:*}"
            local pattern="${source_data#*:}"
            version=$(curl -s "https://registry.hub.docker.com/v2/repositories/$repo/tags?page_size=100" | jq -r '.results[].name' | grep -E "$pattern" | head -1)
            ;;
        "ghcr-tags")
            local repo="${source_data%%:*}"
            local pattern="${source_data#*:}"
            [ "$pattern" = "$source_data" ] && pattern='^v?[0-9]+\.[0-9]+\.[0-9]+$'
            local token
            token=$(curl -s "https://ghcr.io/token?scope=repository:${repo}:pull" | jq -r '.token // empty')
            if [ -n "$token" ]; then
                version=$(ghcr_all_tags "$repo" "$token" | grep -E "$pattern" | sort -V -r | head -1)
            fi
            ;;
        "ghcr-tags-build")
            # For images tagged as <base>-<build-number>-linux-<arch>; sorts by build number to find latest base tag.
            local repo="${source_data%%:*}"
            local pattern="${source_data#*:}"
            [ "$pattern" = "$source_data" ] && pattern='^.*-[0-9]+-linux-amd64$'
            local token
            token=$(curl -s "https://ghcr.io/token?scope=repository:${repo}:pull" | jq -r '.token // empty')
            if [ -n "$token" ]; then
                version=$(ghcr_all_tags "$repo" "$token" \
                    | grep -E "$pattern" \
                    | sort -t'-' -k3 -rn \
                    | head -1 \
                    | sed 's/-[0-9]*-linux-.*$//')
            fi
            ;;
        *)
            return 1
            ;;
    esac
    echo "$version"
}

# Publication date (YYYY-MM-DD) of the latest version, when the source gives it.
# Only github-release gives a date. For other sources the output is empty.
fetch_release_date() {
    local source_type=$1
    local source_data=$2
    case "$source_type" in
        "github-release")
            curl -sL "${GITHUB_AUTH_HEADER[@]}" "https://api.github.com/repos/$source_data/releases/latest" | jq -r '.published_at // empty' | cut -c1-10
            ;;
        "pypi")
            curl -s "https://pypi.org/pypi/$source_data/json" | jq -r '.releases[.info.version][0].upload_time // empty' | cut -c1-10
            ;;
        *)
            echo ""
            ;;
    esac
}

# Apply sed pattern if provided
apply_pattern() {
    local version=$1
    local pattern=$2
    if [ -z "$pattern" ]; then
        echo "$version"
    else
        echo "$version" | sed "$pattern"
    fi
}

# Bump semver patch version (0.1.9 -> 0.1.10)
bump_version() {
    local version=$1
    # Extract optional suffix (e.g., -dev, -beta)
    local suffix=""
    if [[ "$version" == *-* ]]; then
        suffix="-${version#*-}"
        version="${version%%-*}"
    fi
    local major minor patch
    IFS='.' read -r major minor patch <<< "$version"
    patch=$((patch + 1))
    echo "$major.$minor.$patch$suffix"
}

# Main loop through charts
# Folders in watch/ have only a Chart.yaml (no templates). They track versions of things that
# this repository does not deploy as a chart (for example an image pinned in a cluster manifest).
for chart_dir in "$REPO_ROOT"/*/ "$REPO_ROOT"/watch/*/; do
    chart_yaml="$chart_dir/Chart.yaml"
    [ -f "$chart_yaml" ] || continue

    chart_name=$(basename "$chart_dir")
    echo "Checking chart: $chart_name"

    # Parse metadata
    source_type=$(grep "version-source:" "$chart_yaml" | sed 's/.*version-source: *//' | tr -d ' ' || true)
    source_pattern=$(grep "version-pattern:" "$chart_yaml" | sed 's/.*version-pattern: *//' | sed 's/^"\(.*\)"$/\1/' || true)
    # update-mode: "auto" (default) changes Chart.yaml and reports it. "notify" only reports the new version.
    # "silent" changes Chart.yaml like "auto", but sends no report (for charts that are not in use).
    update_mode=$(grep "update-mode:" "$chart_yaml" | sed -E 's/.*update-mode:[[:space:]]*"?([a-z]*)"?.*/\1/' || true)
    [ -z "$update_mode" ] && update_mode="auto"
    version_exclude=$(grep "version-exclude:" "$chart_yaml" | sed 's/.*version-exclude: *"\([^"]*\)".*/\1/' || true)
    current_app_version=$(grep "^appVersion:" "$chart_yaml" | head -1 | sed 's/.*appVersion: *"\([^"]*\)".*/\1/' || true)
    current_chart_version=$(grep "^version:" "$chart_yaml" | head -1 | sed 's/.*version: *//' | tr -d ' ' || true)

    if [ -z "$source_type" ]; then
        echo "  Skipping: No version-source found."
        continue
    fi

    # deployed-in: the deployed version is not kept in this Chart.yaml. It is the label or annotation
    # app.kubernetes.io/version in the listed files of the repository k3s (paths relative to K3S_DIR,
    # separated by commas). All files must show the same version.
    deployed_in=$(grep -E '^  deployed-in:' "$chart_yaml" | sed -E 's/^  deployed-in:[[:space:]]*"?([^"]*)"?[[:space:]]*$/\1/' || true)
    if [ -n "$deployed_in" ]; then
        if [ -z "$K3S_DIR" ] || [ ! -d "$K3S_DIR" ]; then
            echo "  Error: K3S_DIR is not set, cannot read the deployed version."
            ERRORS_FOUND="$ERRORS_FOUND\n- **$chart_name**: the k3s files are not available (deployed-in)"
            continue
        fi
        deployed_versions=""
        deployed_fail=""
        for rel in ${deployed_in//,/ }; do
            dv=$(grep -E 'app\.kubernetes\.io/version:' "$K3S_DIR/$rel" 2>/dev/null | head -1 | sed -E 's/.*version:[[:space:]]*"?([^" ]+)"?.*/\1/')
            if [ -z "$dv" ]; then
                deployed_fail="no app.kubernetes.io/version in $rel"
                break
            fi
            deployed_versions="$deployed_versions $(apply_pattern "$dv" "$source_pattern")"
        done
        if [ -z "$deployed_fail" ] && [ "$(echo $deployed_versions | tr ' ' '\n' | sort -u | wc -l | tr -d ' ')" != "1" ]; then
            deployed_fail="the files show different versions:$deployed_versions"
        fi
        if [ -n "$deployed_fail" ]; then
            echo "  Error: $deployed_fail"
            ERRORS_FOUND="$ERRORS_FOUND\n- **$chart_name**: $deployed_fail"
            continue
        fi
        current_app_version=$(echo $deployed_versions | cut -d' ' -f1)
    fi

    # Fetch and clean latest
    echo "  Source image: $source_type"
    if ! latest_raw=$(fetch_latest "${source_type%%:*}" "${source_type#*:}" 2>&1); then
        echo "  Error: Unsupported source type '${source_type%%:*}'."
        ERRORS_FOUND="$ERRORS_FOUND\n- **$chart_name**: unsupported source type '${source_type%%:*}'"
        continue
    fi

    # Check raw value before applying the pattern: prefix patterns (e.g. s|^|sha-|)
    # would otherwise turn an empty fetch result into a bogus version.
    [ -n "$latest_raw" ] && latest_clean=$(apply_pattern "$latest_raw" "$source_pattern") || latest_clean=""

    if [ -z "$latest_clean" ]; then
        echo "  Error: Could not fetch latest version."
        ERRORS_FOUND="$ERRORS_FOUND\n- **$chart_name**: could not fetch latest version from $source_type"
        continue
    fi

    if [ -n "$version_exclude" ] && [ "$latest_clean" = "$version_exclude" ]; then
        echo "  Skipping excluded version: $latest_clean"
        continue
    fi

    echo "  Current: $current_app_version | Latest: $latest_clean"

    # Notify only: report each run until the chart is updated by hand. Do not change files.
    if [ "$update_mode" = "notify" ]; then
        if [ "$current_app_version" != "$latest_clean" ]; then
            release_date=$(fetch_release_date "${source_type%%:*}" "${source_type#*:}")
            echo "  Notify only: new version $latest_clean (chart has $current_app_version)"
            PENDING_FOUND="$PENDING_FOUND\n- **$chart_name**: new version $latest_clean${release_date:+ (released $release_date)}, chart has $current_app_version"
        else
            echo "  Up to date (notify only)."
        fi
        continue
    fi

    # Compare and Update
    if [ "$current_app_version" != "$latest_clean" ]; then
        bump_chart=$(grep -E '^  version-bump-chart:' "$chart_yaml" | sed 's/.*: *"\?//;s/"\?$//')
        if [ "$bump_chart" = "false" ]; then
            echo "  🚀 Update found! Bumping to App: $latest_clean | Chart: $current_chart_version (chart version pinned)"
            sed -i.bak \
                -e "s|^appVersion:.*|appVersion: \"$latest_clean\"|"\
                "$chart_yaml"
        else
            new_chart_version=$(bump_version "$current_chart_version")
            echo "  🚀 Update found! Bumping to App: $latest_clean | Chart: $new_chart_version"
            sed -i.bak \
                -e "s|^appVersion:.*|appVersion: \"$latest_clean\"|"\
                -e "s|^version:.*|version: $new_chart_version|" \
                "$chart_yaml"
        fi
        rm -f "$chart_yaml.bak"

        # Update image.tag in values.yaml if it has a non-empty tag (for wrapper charts)
        values_yaml="$chart_dir/values.yaml"
        if [ -f "$values_yaml" ] && grep -qE 'tag: ".+"' "$values_yaml"; then
            sed -i.bak \
                -e 's|tag: "[^"][^"]*"|tag: "'"$latest_clean"'"|' \
                "$values_yaml"
            rm -f "$values_yaml.bak"
            echo "  Updated values.yaml image.tag"
        fi

        if [ "$update_mode" = "silent" ]; then
            SILENT_FOUND="$SILENT_FOUND\n- **$chart_name**: $current_app_version ➔ $latest_clean (Chart v$new_chart_version)"
        else
            UPDATES_FOUND="$UPDATES_FOUND\n- **$chart_name**: $current_app_version ➔ $latest_clean (Chart v$new_chart_version)"
        fi
    else
        echo "  Up to date."
    fi
done

# Output summary for GH Actions
if [ -n "$UPDATES_FOUND" ]; then
    echo -e "$UPDATES_FOUND" > "$REPO_ROOT/update_summary.txt"
fi

if [ -n "$SILENT_FOUND" ]; then
    echo -e "$SILENT_FOUND" > "$REPO_ROOT/silent_summary.txt"
fi

if [ -n "$PENDING_FOUND" ]; then
    echo -e "$PENDING_FOUND" > "$REPO_ROOT/pending_summary.txt"
fi

if [ -n "$ERRORS_FOUND" ]; then
    echo -e "$ERRORS_FOUND" > "$REPO_ROOT/errors_summary.txt"
fi

exit 0
