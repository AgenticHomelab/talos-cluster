"""Compare the effective ingress contract with Kustomize and local Helm renders."""
import json
import os
import re
import subprocess
from pathlib import Path

CHARTS = Path(os.environ["HELM_CHARTS_DIR"])
KUBE = os.environ["HELM_KUBERNETES_VERSION"]
APP = "app.kubernetes.io/"
controllers = {}
services = {}
policies = {}
routes = set()
unprotected = set()


def run(*cmd, data=None):
    return subprocess.run(cmd, check=True, text=True, input=data, stdout=subprocess.PIPE).stdout


def load(text, kinds):
    select = " or ".join(f'.kind == "{k}"' for k in kinds.split())
    docs = run("yq", "-o=json", "-I=0", f"select({select})", "-", data=text)
    return [json.loads(line) for line in docs.splitlines()]


def render(release):
    spec = release["spec"]
    ns = release["metadata"]["namespace"]
    name = release["metadata"]["name"]
    if spec.get("targetNamespace"):
        assert spec["targetNamespace"] == ns
        name = f"{ns}-{name}"
    name = spec.get("releaseName", name)
    if "chartRef" in spec:
        ref = spec["chartRef"]
        assert ref["kind"] == "OCIRepository" and ref["name"] == "bjw-s-app-template"
        version = run("yq", "-r", ".spec.ref.tag", "kubernetes/flux/repositories/bjw-s-app-template.yaml").strip()
        chart = f"app-template-{version}.tgz"
    else:
        source = spec["chart"]["spec"]
        chart = f'{source["chart"]}-{source["version"]}.tgz'
    # Render inline values only, with synthetic substitution and no live valuesFrom lookups.
    values = json.dumps(spec["values"]).replace("${BASE_DOMAIN}", "example.invalid")
    values = re.sub(r"\$\{[A-Z_0-9]+_IP\}", "192.0.2.1", values)
    values = re.sub(r"\$\{LONGHORN_INITIATOR_CIDR_[123]\}", "192.0.2.1/32", values)
    output = run("helm", "template", name, CHARTS / chart, "--namespace", ns,
                 "--kube-version", KUBE, "-f", "-", data=values)
    for obj in load(output, "Deployment StatefulSet DaemonSet Service Ingress NetworkPolicy"):
        kind, meta, body = obj["kind"], obj["metadata"], obj["spec"]
        assert meta.get("namespace", ns) == ns
        if kind == "Service":
            if body.get("type") == "LoadBalancer" and ns in ("mumble", "valheim"):
                assert meta["annotations"]["network-exposure"] == "public"
            services[meta["name"]] = (ns, body)
        elif kind == "Ingress":
            for rule in body["rules"]:
                for path in rule["http"]["paths"]:
                    backend = path["backend"]["service"]
                    routes.add((backend["name"], backend["port"]["number"]))
        elif kind == "NetworkPolicy":
            # A second policy could widen ingress even when our policy is correct.
            assert ns in ("longhorn-system", "traefik", "alloy", "cnpg-system"), ns
        else:
            template = body["template"]
            labels = template["metadata"]["labels"]
            if ns == "longhorn-system":
                if labels.get("app") != "longhorn-manager":
                    continue
                assert any(p["name"] == "manager" and p["containerPort"] == 9500
                           for c in template["spec"]["containers"] for p in c.get("ports", []))
                selector = {"app": "longhorn-manager"}
            else:
                selector = {APP + key: labels[APP + key] for key in ("name", "instance", "component", "controller")
                            if APP + key in labels}
                assert APP + "name" in selector and APP + "instance" in selector
            if ns not in ("traefik", "alloy", "cnpg-system"):
                unprotected.add(meta["name"])
            assert meta["name"] not in controllers
            controllers[meta["name"]] = (ns, selector)


for unit in ("authentik", "matrix", "matrix-element", "matrix-signal", "matrix-whatsapp",
             "borgwarehouse", "mumble", "valheim", "longhorn", "traefik", "alloy", "cloudnative-pg"):
    category = "infrastructure" if unit in ("authentik", "longhorn", "traefik", "cloudnative-pg") else (
        "observability" if unit == "alloy" else "applications")
    manifests = run("kubectl", "kustomize", f"kubernetes/{category}/{unit}/app")
    for item in load(manifests, "HelmRelease NetworkPolicy CronJob Cluster IngressRoute IngressRouteTCP"):
        kind, metadata, spec = item["kind"], item["metadata"], item["spec"]
        ns, name = metadata["namespace"], metadata["name"]
        if kind == "HelmRelease":
            render(item)
        elif kind == "NetworkPolicy":
            assert item["apiVersion"] == "networking.k8s.io/v1"
            policies[ns, name] = spec
        elif kind == "CronJob":
            labels = spec["jobTemplate"]["spec"]["template"]["metadata"]["labels"]
            controllers[name] = (ns, labels)
        elif kind == "Cluster":
            # CNPG attaches the cluster label to both bootstrap Jobs and instances.
            assert name == f"{ns}-postgres"
            controllers[name] = (ns, {"cnpg.io/cluster": name, "cnpg.io/podRole": "instance"})
            controllers[name + "-peer"] = (ns, {"cnpg.io/cluster": name})
        else:
            for route in spec["routes"]:
                for svc in route["services"]:
                    routes.add((svc["name"], svc["port"]))


def service(name, target, ports, public=False):
    ns, spec = services[name]
    assert (ns, spec["selector"]) == controllers[target], name
    actual = {(p.get("protocol", "TCP"), p["port"], p["targetPort"]) for p in spec["ports"]}
    assert actual == set(ports), (name, actual)
    if public:
        assert spec["type"] == "LoadBalancer" and spec["externalTrafficPolicy"] == "Local", name


def check(target, policy, *grants):
    ns, labels = controllers[target]
    assert labels
    unprotected.discard(target)
    rules = []
    for sources, ports in grants:
        rule = {"ports": [{"protocol": proto, "port": port} for proto, port in ports]}
        if sources:
            peers = []
            for source in sources:
                other, selector = controllers[source]
                assert selector
                peer = {"podSelector": {"matchLabels": selector}}
                if other != ns:
                    peer["namespaceSelector"] = {"matchLabels": {"kubernetes.io/metadata.name": other}}
                peers.append(peer)
            rule["from"] = peers
        else:
            assert target in ("mumble", "valheim", "valheim2")
        rules.append(rule)
    expected = {"podSelector": {"matchLabels": labels}, "policyTypes": ["Ingress"], "ingress": rules}
    assert policies.pop((ns, policy)) == expected, (ns, policy)


def tcp(*ports):
    return [("TCP", p) for p in ports]


edge = ["traefik"]
synapse = "matrix-synapse"
mas = "matrix-mas"
bridges = ["mautrix-signal", "mautrix-whatsapp"]
assert routes == {("authentik-server", 80), ("matrix-element", 80), (synapse, 8008),
                  ("matrix-discovery", 8080), (mas, 8080), ("borgwarehouse-web", 3000),
                  ("borgwarehouse-ssh", 22)}, routes
service("authentik-server", "authentik-server", [("TCP", 80, 9000), ("TCP", 443, 9443)])
check("authentik-server", "server-ingress", (edge, tcp(9000)))
check("authentik-worker", "deny-worker-ingress")
for target, port in [(synapse, 8008), (mas, 8080), ("matrix-discovery", 8080),
                     ("matrix-element", 80), (bridges[0], 29328), (bridges[1], 29318)]:
    service(target, target, [("TCP", port, port)])
check(synapse, "synapse-ingress", (edge + [mas] + bridges, tcp(8008)))
check(mas, "mas-ingress", (edge + [synapse], tcp(8080)))
check("matrix-discovery", "discovery-ingress", (edge, tcp(8080)))
check("matrix-element", "element-ingress", (edge, tcp(80)))
for bridge, port in zip(bridges, (29328, 29318)):
    check(bridge, "appservice-ingress", ([synapse], tcp(port)))
for db, clients in [("authentik-postgres", ["authentik-server", "authentik-worker"]),
                    ("matrix-postgres", [synapse, mas] + bridges)]:
    check(db, "postgres-ingress", ([db + "-peer"] + clients, tcp(5432)),
          (["cnpg-system-cloudnative-pg"], tcp(8000)), (["alloy"], tcp(9187)))

service("borgwarehouse-web", "borgwarehouse", [("TCP", 3000, 3000)])
service("borgwarehouse-ssh", "borgwarehouse", [("TCP", 22, 22)])
check("borgwarehouse", "borgwarehouse-ingress", (edge, tcp(22, 3000)), (["borgwarehouse-maintenance"], tcp(3000)))
check("borgwarehouse-maintenance", "deny-maintenance-ingress")
for target, policy, ports in [
    ("mumble", "voice-ingress", [("TCP", 64738), ("UDP", 64738)]),
    ("valheim", "valheim-ingress", [("UDP", p) for p in (2456, 2457, 2458)]),
    ("valheim2", "valheim2-ingress", [("UDP", p) for p in (2459, 2460, 2461)]),
]:
    service(target, target, [(proto, p, p) for proto, p in ports], public=True)
    check(target, policy, ([], ports))

controllers["probe"] = ("longhorn-system", {APP + "name": "node-rejoin-network-check"})
service("longhorn-backend", "longhorn-manager", [("TCP", 9500, "manager")])
check("longhorn-manager", "allow-node-rejoin-check", (["probe"], tcp(9500)))
assert not unprotected, unprotected
assert not policies, list(policies)
print("PASS: workload ingress, internal peers, public listeners and the node rejoin exception match rendered charts.")
