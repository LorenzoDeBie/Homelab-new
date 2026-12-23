#!/usr/bin/env bash
# Renders the Talos machine configs with plain talosctl.
#
#   ./render.sh                    write a config per node, plus talosconfig
#   ./render.sh check              do the same with throwaway secrets, then delete it
#   ./render.sh upgrade-commands   print the Talos upgrade command per node
#
# Inputs: cluster.env, nodes.conf, schematics/, patches/ and talsecret.sops.yaml.
#
# The output holds every cluster secret. It goes to clusterconfig/, which is
# git-ignored; set OUT_DIR to write it elsewhere. The decrypted secrets bundle
# itself is never written to disk: sops passes it to talosctl through a pipe.
#
# `check` needs no age key or cluster access, so use it to validate a change.
# See UPGRADE.md for how to apply one.
set -euo pipefail
umask 077

cd "$(dirname "${BASH_SOURCE[0]}")"
source ./cluster.env

OUT_DIR=${OUT_DIR:-clusterconfig}
THROWAWAY_SECRETS=
if [[ -z ${SOPS_AGE_KEY_FILE:-} && -f ../age.key ]]; then
  export SOPS_AGE_KEY_FILE=$PWD/../age.key
fi

die() { echo "error: $*" >&2; exit 1; }

nodes() { grep -vE '^[[:space:]]*(#|$)' nodes.conf; }

# Image Factory's schematic ID is the SHA-256 of the schematic in canonical form,
# which is how the files in schematics/ are formatted.
installer_image() {
  local file=schematics/$1.yaml id
  [[ -f $file ]] || die "no such schematic: $file"
  id=$(openssl dgst -sha256 -r "$file")
  echo "factory.talos.dev/nocloud-installer/${id%% *}:$TALOS_VERSION"
}

# Runs `talosctl gen config` with the secrets bundle.
gen_config() {
  local cmd
  cmd=(talosctl gen config "$CLUSTER_NAME" "$CLUSTER_ENDPOINT"
    --talos-version "$CONFIG_FORMAT"
    --kubernetes-version "${KUBERNETES_VERSION#v}"
    --additional-sans "$CERT_SANS"
    --with-docs=false --with-examples=false --force "$@")
  if [[ -n $THROWAWAY_SECRETS ]]; then
    "${cmd[@]}" --with-secrets "$THROWAWAY_SECRETS"
  else
    sops exec-file talsecret.sops.yaml "$(printf '%q ' "${cmd[@]}") --with-secrets {}"
  fi
}

render() {
  local name role address schematic image out
  local control_planes=()
  mkdir -p "$OUT_DIR"

  # Read nodes on fd 3, so nothing in the loop can eat the list from stdin.
  while read -r name role address schematic <&3; do
    [[ $role == controlplane || $role == worker ]] || die "$name: unknown role '$role'"
    grep -qF "address: $address/" "patches/nodes/$name.yaml" ||
      die "$name: nodes.conf says $address, but patches/nodes/$name.yaml doesn't"
    image=$(installer_image "$schematic")

    out=$OUT_DIR/$CLUSTER_NAME-$name.yaml
    local patches=(--config-patch @patches/all.yaml)
    if [[ $role == controlplane ]]; then
      patches+=(--config-patch @patches/controlplane.yaml)
      control_planes+=("$address")
    fi
    patches+=(--config-patch "@patches/nodes/$name.yaml")

    gen_config --output-types "$role" --output "$out" \
      --install-disk "$INSTALL_DISK" --install-image "$image" "${patches[@]}"
    talosctl validate --mode cloud --config "$out"
  done 3< <(nodes)

  gen_config --output-types talosconfig --output "$OUT_DIR/talosconfig"
  talosctl --talosconfig "$OUT_DIR/talosconfig" config endpoint "${control_planes[@]}"
}

check() {
  OUT_DIR=$(mktemp -d)
  trap 'rm -rf "$OUT_DIR"' EXIT
  THROWAWAY_SECRETS=$OUT_DIR/throwaway-secrets.yaml
  talosctl gen secrets --output-file "$THROWAWAY_SECRETS"
  render
}

upgrade_commands() {
  local name role address schematic image
  while read -r name role address schematic; do
    image=$(installer_image "$schematic")
    echo "# $name"
    echo "talosctl --talosconfig clusterconfig/talosconfig --nodes $address upgrade --image $image"
  done < <(nodes)
}

case ${1:-render} in
  render) render ;;
  check) check ;;
  upgrade-commands) upgrade_commands ;;
  *) die "unknown command '$1' (use: render, check, upgrade-commands)" ;;
esac
