#!/usr/bin/env bash
set -euo pipefail

model=
sku=GlobalProvisionedManaged
name=
resource_id=
model_version=
ptu=
spillover_name=
spillover_capacity=
dry_run=false
wait_for_ready=false
confirmed=false

usage() {
    cat <<'EOF'
Usage:
  foundry_ptu.sh deploy RESOURCE_ID --model MODEL [--name NAME] [--dry-run] [--wait]
                       [--model-version VERSION] [--ptu COUNT] [--sku GlobalProvisionedManaged]
                       [--spillover-name NAME] [--spillover-capacity COUNT]
  foundry_ptu.sh delete RESOURCE_ID --model MODEL [--name NAME] (--yes | --dry-run)

For RESOURCE_ID, copy the Resource ID from the Foundry account's Resource JSON
in the Azure portal. It must end in /accounts/<name>.
Deploy creates MODEL-ptu with GlobalProvisionedManaged and sets traffic
spillover to MODEL-global-standard, an active GlobalStandard deployment of
the same OpenAI model and version. Defaults use catalog minimum capacities.
The spillover target must be ready before the PTU is created. Use --wait to
also wait up to 10 minutes for the PTU. Delete leaves the spillover in place.
EOF
}

usage_error() {
    printf 'Error: %s\n' "$1" >&2
    usage >&2
    exit 2
}

fail() {
    printf 'Error: %s\n' "$1" >&2
    exit 1
}

is_ptu_sku() {
    case "$1" in
        GlobalProvisionedManaged|DataZoneProvisionedManaged|ProvisionedManaged) return 0 ;;
        *) return 1 ;;
    esac
}

valid_capacity() {
    local value=$1
    [[ $value =~ ^(0|[1-9][0-9]{0,9})$ ]] && (( value <= 2147483647 ))
}

positive_capacity() {
    local value=$1 option=$2
    [[ $value =~ ^0*([1-9][0-9]{0,9})$ ]] || usage_error "$option must be a positive 32-bit integer."
    value=${BASH_REMATCH[1]}
    valid_capacity "$value" || usage_error "$option must be a positive 32-bit integer."
    printf '%s\n' "$value"
}

action=${1:-}
case "$action" in
    deploy|delete) shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage_error "Specify deploy or delete." ;;
esac
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --dry-run) dry_run=true ;;
        --wait) [[ $action == deploy ]] || usage_error "--wait is only for deploy."; wait_for_ready=true ;;
        --yes) [[ $action == delete ]] || usage_error "--yes is only for delete."; confirmed=true ;;
        --name|--name=*|--model|--model=*|--sku|--sku=*|--model-version|--model-version=*|--ptu|--ptu=*|\
        --spillover-name|--spillover-name=*|--spillover-capacity|--spillover-capacity=*)
            option=${1%%=*}
            if [[ $1 == *=* ]]; then
                value=${1#*=}
            else
                (( $# >= 2 )) && [[ $2 != --* ]] || usage_error "$option requires a value."
                shift
                value=$1
            fi
            [[ -n $value ]] || usage_error "$option requires a value."
            [[ $option == --name || $option == --model || $action == deploy ]] ||
                usage_error "$option is only for deploy."
            case "$option" in
                --name) name=$value ;;
                --model) model=$value ;;
                --sku) sku=$value ;;
                --model-version) model_version=$value ;;
                --ptu) ptu=$(positive_capacity "$value" "$option") ;;
                --spillover-name) spillover_name=$value ;;
                --spillover-capacity) spillover_capacity=$(positive_capacity "$value" "$option") ;;
            esac
            ;;
        -*) usage_error "Unknown option: $1" ;;
        *)
            [[ -z $resource_id ]] || usage_error "Specify one Resource ID."
            resource_id=$1
            ;;
    esac
    shift
done

guid='[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}'
account_pattern="^/subscriptions/($guid)/resourceGroups/([[:alnum:]_.()-]{1,90})/providers/Microsoft\.CognitiveServices/accounts/([a-z0-9][a-z0-9_.-]{1,63})/?$"
shopt -s nocasematch
[[ $resource_id =~ $account_pattern ]] || usage_error "Use the Foundry account's Resource ID, not a project ID or URL."
subscription=${BASH_REMATCH[1]}
group=${BASH_REMATCH[2]}
account=${BASH_REMATCH[3]}
shopt -u nocasematch

[[ $model =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || usage_error "Specify a valid OpenAI model ID with --model."
name=${name:-"$model-ptu"}
name_pattern='^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$'
[[ $name =~ $name_pattern ]] || usage_error "Invalid deployment name; specify --name."
if [[ $action == deploy ]]; then
    [[ $sku == GlobalProvisionedManaged ]] ||
        usage_error "Global Standard spillover requires --sku GlobalProvisionedManaged."
    spillover_name=${spillover_name:-"$model-global-standard"}
    [[ $spillover_name =~ $name_pattern ]] || usage_error "Invalid spillover deployment name; specify --spillover-name."
    shopt -s nocasematch
    [[ $name != "$spillover_name" ]] || usage_error "--name and --spillover-name must be different."
    shopt -u nocasematch
fi
if [[ $action == delete && $confirmed == false && $dry_run == false ]]; then
    usage_error "Use --yes to confirm deletion, or --dry-run to preview."
fi
command -v az >/dev/null 2>&1 || fail "Azure CLI (az) was not found on PATH."

deployment_root="${resource_id%/}/deployments"
target="$deployment_root/$name"

run_az() {
    local status
    az "$@" || {
        status=$?
        printf 'Error: Azure CLI exited with status %s for %s.\n' "$status" "${resource_id%/}" >&2
        return "$status"
    }
}

account_az() {
    run_az cognitiveservices account "$@" \
        --subscription "$subscription" "--resource-group=$group" --name "$account"
}

deployments=$(account_az deployment list --output tsv \
    --query "map(&[name, properties.model.name || '-', properties.model.format || '-', sku.name || '-',
    properties.model.version || '-', properties.provisioningState || '-', to_string(sku.capacity || '-')], @)")

deployment_row() (
    shopt -s nocasematch
    while IFS= read -r row; do
        IFS=$'\t' read -r listed_name _ <<< "$row"
        if [[ $listed_name == "$1" ]]; then
            printf '%s\n' "$row"
            break
        fi
    done <<< "$deployments"
)

existing_row=$(deployment_row "$name")
IFS=$'\t' read -r existing listed_model listed_format listed_sku _ <<< "$existing_row"

if [[ $action == delete ]]; then
    if [[ -z $existing ]]; then
        printf 'No deployment at %s; nothing to delete.\n' "$target"
    elif [[ $listed_model != "$model" || $listed_format != OpenAI ]] || ! is_ptu_sku "$listed_sku"; then
        fail "Refusing to delete $target: not an OpenAI $model PTU deployment."
    elif [[ $dry_run == true ]]; then
        printf 'Would delete %s (%s).\n' "$target" "$listed_sku"
    else
        printf 'Deleting %s (%s).\n' "$target" "$listed_sku"
        account_az deployment delete --deployment-name "$existing" --output none
        printf 'Deployment deleted: %s.\n' "$target"
    fi
    exit 0
fi

[[ -z $existing ]] || fail "Deployment already exists at $target; choose another --name."

select_catalog_row() {
    local catalog_sku=$1 requested_version=$2
    local query catalog row candidate preferred selected default_row
    local matches=0 defaults=0 versions=
    query="[?name=='$model' && format=='OpenAI' && version && contains(skus[].name || \`[]\`, '$catalog_sku')].{
        version:version, preferred:isDefaultVersion, capacity:(skus[?name=='$catalog_sku'] | [0].capacity)
    } | [].[version, to_string(preferred == \`true\`),
        to_string(capacity.minimum || \`-1\`), to_string(capacity.maximum || \`-1\`),
        to_string(capacity.step || \`0\`), join(',', map(&to_string(@), capacity.allowedValues || \`[]\`))]"
    catalog=$(account_az list-models --query "$query" --output tsv) || return "$?"
    while IFS= read -r row; do
        IFS=$'\t' read -r candidate preferred _ <<< "$row"
        [[ -n $candidate && ( -z $requested_version || $candidate == "$requested_version" ) ]] || continue
        matches=$((matches + 1))
        selected=$row
        versions="${versions:+$versions, }$candidate"
        if [[ $preferred == true ]]; then
            defaults=$((defaults + 1))
            default_row=$row
        fi
    done <<< "$catalog"
    if (( matches == 0 )); then
        fail "This account does not list $model${requested_version:+ version $requested_version} for $catalog_sku."
    elif (( matches > 1 )); then
        (( defaults == 1 )) || fail "Specify --model-version for $catalog_sku. Available: $versions."
        selected=$default_row
    fi
    printf '%s\n' "$selected"
}

select_capacity() {
    local row=$1 count=$2 option=$3 unit=$4
    local minimum maximum step allowed allowed_values value allowed_match=false
    local invalid="Azure CLI returned invalid capacity metadata for $model $version ($option)."
    IFS=$'\t' read -r _ _ minimum maximum step allowed <<< "$row"
    if [[ -n $allowed ]]; then
        IFS=, read -r -a allowed_values <<< "$allowed"
        minimum=-1
        for value in "${allowed_values[@]}"; do
            valid_capacity "$value" || fail "$invalid"
            if (( minimum < 0 || value < minimum )); then minimum=$value; fi
            if [[ $count == "$value" ]]; then allowed_match=true; fi
        done
        if [[ -n $count && $allowed_match == false ]]; then
            fail "$count $unit is not allowed. Allowed values: $allowed."
        fi
    else
        [[ $minimum == -1 ]] || valid_capacity "$minimum" || fail "$invalid"
        [[ $maximum == -1 ]] || valid_capacity "$maximum" || fail "$invalid"
        valid_capacity "$step" || fail "$invalid"
    fi
    if [[ -z $count ]]; then
        (( minimum > 0 )) || fail "No positive minimum for $unit in the catalog; specify $option."
        count=$minimum
    fi
    if [[ -z $allowed ]] && {
        (( minimum >= 0 && count < minimum )) ||
        (( maximum >= 0 && count > maximum )) ||
        { (( minimum >= 0 && step > 0 )) && (( (count - minimum) % step != 0 )); }
    }; then
        fail "$count $unit is not allowed (minimum=$minimum, maximum=$maximum, step=$step)."
    fi
    printf '%s\n' "$count"
}

wait_ready() {
    run_az resource wait --ids "$1" --subscription "$subscription" \
        --created --interval 10 --timeout 600 --output none
}

create_deployment() {
    local deployment_name=$1 deployment_sku=$2 capacity=$3
    shift 3
    account_az deployment create --deployment-name "$deployment_name" \
        --model-format OpenAI --model-name "$model" "--model-version=$version" \
        --sku-name "$deployment_sku" --sku-capacity "$capacity" "$@" \
        --query properties.provisioningState --output tsv
}

prepare_spillover() {
    local row listed_name listed_model listed_format listed_sku listed_version state listed_capacity
    row=$(deployment_row "$spillover_name")
    if [[ -n $row ]]; then
        IFS=$'\t' read -r listed_name listed_model listed_format listed_sku listed_version state listed_capacity <<< "$row"
        if [[ $listed_model != "$model" || $listed_format != OpenAI ||
              $listed_sku != GlobalStandard || $listed_version != "$version" ]]; then
            fail "Spillover $spillover_name must be GlobalStandard for OpenAI $model version $version; choose another --spillover-name."
        fi
        if [[ -n $spillover_capacity && $listed_capacity != "$spillover_capacity" ]]; then
            fail "Spillover $spillover_name has capacity $listed_capacity; choose another name or omit --spillover-capacity."
        fi
        spillover_name=$listed_name
        printf 'Using existing Global Standard spillover: %s (capacity %s).\n' "$spillover_name" "$listed_capacity"
    else
        row=$(select_catalog_row GlobalStandard "$version")
        spillover_capacity=$(select_capacity "$row" "$spillover_capacity" --spillover-capacity 'Global Standard capacity')
        if [[ $dry_run == true ]]; then
            printf 'Would create Global Standard spillover %s: %s %s, capacity %s.\n' \
                "$spillover_name" "$model" "$version" "$spillover_capacity"
            return
        fi
        printf 'Creating Global Standard spillover %s: %s %s, capacity %s.\n' \
            "$spillover_name" "$model" "$version" "$spillover_capacity"
        state=$(create_deployment "$spillover_name" GlobalStandard "$spillover_capacity")
    fi
    case "$state" in
        Succeeded) ;;
        Accepted|Creating)
            if [[ $dry_run == true ]]; then
                printf 'Would wait for spillover %s (%s).\n' "$spillover_name" "$state"
            else
                printf 'Waiting for spillover %s (%s).\n' "$spillover_name" "$state"
                wait_ready "$deployment_root/$spillover_name"
            fi
            ;;
        *) fail "Spillover $spillover_name is not active (state: ${state:-unknown}); PTU was not submitted." ;;
    esac
}

ptu_row=$(select_catalog_row "$sku" "$model_version")
IFS=$'\t' read -r version _ <<< "$ptu_row"
ptu=$(select_capacity "$ptu_row" "$ptu" --ptu PTU)
prepare_spillover

if [[ $dry_run == true ]]; then
    printf 'Would deploy %s: %s %s, %s, %s PTU, spillover %s.\n' \
        "$target" "$model" "$version" "$sku" "$ptu" "$spillover_name"
    exit 0
fi

printf 'Submitting %s: %s %s, %s, %s PTU, spillover %s.\n' \
    "$target" "$model" "$version" "$sku" "$ptu" "$spillover_name"
state=$(create_deployment "$name" "$sku" "$ptu" --spillover-deployment-name "$spillover_name")
case "$state" in
    Succeeded) ;;
    Accepted|Creating)
        printf 'Deployment submitted (%s); not ready yet.\n' "$state"
        [[ $wait_for_ready == true ]] || exit 0
        wait_ready "$target"
        ;;
    *) fail "Azure returned provisioning state ${state:-unknown}; inspect $target before retrying." ;;
esac
linked_spillover=$(account_az deployment show --deployment-name "$name" \
    --query properties.spilloverDeploymentName --output tsv)
shopt -s nocasematch
[[ $linked_spillover == "$spillover_name" ]] ||
    fail "Azure reports spillover '${linked_spillover:-none}' for $target; expected '$spillover_name'."
printf 'Deployment ready: %s (spillover: %s).\n' "$target" "$spillover_name"
