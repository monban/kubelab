out_dir := "_out"
cilium_version := "1.20.5"
patches := 'disable-controlplane-taint.yaml disable-flannel.yaml ' + out_dir / 'cilium-patch.yaml'
talos_iso := "metal-amd64.iso"
incus_pool := 'default'
incus_domain := '.incus'
incus_network := 'incusbr0'
talos_iso_uri := 'https://github.com/siderolabs/talos/releases/download/v1.14.7/metal-amd64.iso'

# dashboard:
#     nodes := `find {{out_dir}}/vm -type f -exec basename {} \;`
#     talosctl dashboard --talosconfig {{out_dir}}/config/talosconfig -n {{append(incus_domain, nodes)}}

setup name='kubelab': config && (configure-controlplane name '-i') (bootstrap-cluster name)
    incus project create {{name}}
    incus project switch {{name}}

    just createvm kubelab-controlplane
    just createvm kubelab-worker

    sleep 10; # TODO: is there a better way to make sure the node is ready for the next step?

createvm name:
    @incus storage volume show {{incus_pool}} {{talos_iso}} || just import-talos-volume
    mkdir -p {{out_dir}}/vm
    incus init --empty --vm \
        {{name}} \
        -s {{incus_pool}} \
        -n {{incus_network}} \
        -c limits.cpu=2 \
        -c limits.memory=4GiB \
        -d root,size=20GiB 
    incus storage volume attach {{incus_pool}} {{talos_iso}} {{name}} install-media
    incus start {{name}}
    incus wait {{name}} ip
    incus list {{name}} -c 4 -f csv | cut -f1 -d' ' > {{out_dir}}/vm/{{name}}

configure-controlplane name flags='':
    talosctl apply-config {{flags}} --talosconfig {{out_dir}}/config/talosconfig -n {{name}}{{incus_domain}} -e {{name}}{{incus_domain}} -f {{out_dir}}/config/controlplane.yaml

bootstrap-cluster name: (wait-for-etcd name)
    talosctl bootstrap --talosconfig {{out_dir}}/config/talosconfig -n {{name}}{{incus_domain}} -e {{name}}{{incus_domain}} 

import-talos-volume:
    if [[ ! -f {{out_dir}}/{{talos_iso}} ]]; then \
        just download-talos-volume; \
    fi
    incus storage volume import -t iso default {{out_dir}}/{{talos_iso}} {{talos_iso}}

download-talos-volume:
    wget -O {{out_dir}}/{{talos_iso}} {{talos_iso_uri}}

config: cilium-patch generate-secrets
    mkdir -p {{out_dir}}/config/
    talosctl gen config \
        --force \
        --output {{out_dir}}/config/ \
        --with-secrets {{out_dir}}/secrets.yaml \
        {{prepend('--config-patch ', patches)}} \
        kubelab 'https://kubelab.incus'

cilium-patch: cilium-yaml
    mkdir -p {{out_dir}}
    cp cilium-patch-header.yaml {{out_dir}}/cilium-patch.yaml
    sed 's/^/  /' {{out_dir}}/cilium.yaml >> {{out_dir}}/cilium-patch.yaml

cilium-yaml:
    mkdir -p {{out_dir}}
    helm repo add cilium https://helm.cilium.io/
    helm template \
        cilium \
        cilium/cilium \
        --version {{cilium_version}} \
        --namespace kube-system \
        --set ipam.mode=kubernetes \
        --set bpf.hostLegacyRouting=true \
        --set kubeProxyReplacement=true \
        --set securityContext.capabilities.ciliumAgent="{CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}" \
        --set securityContext.capabilities.cleanCiliumState="{NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}" \
        --set cgroup.autoMount.enabled=false \
        --set cgroup.hostRoot=/sys/fs/cgroup \
        --set k8sServiceHost=localhost \
        --set k8sServicePort=7445 > {{out_dir}}/cilium.yaml

generate-secrets force='':
    -talosctl gen secrets {{force}} -o {{out_dir}}/secrets.yaml

clean-config:
    rm -rf _out/config

clean-vm:
    find {{out_dir}}/vm -type f -exec basename {} \; | xargs -n1 -r incus delete -f
    rm {{out_dir}}/vm/*

wait-for-etcd name:
    #!/usr/bin/env bash
    until talosctl service -e kubelab.incus -n kubelab.incus etcd status | grep -q 'STATE[[:space:]]\+Preparing';  do 
        echo "Waiting for etdc to enter Preparing state"
        sleep 5
    done
