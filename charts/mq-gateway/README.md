# MQ Gateway Helm chart

This chart runs MQ Gateway, which serves MQTT 3.1.1, MQTT 5.0, AMQP 1.0
and Kafka clients on NATS. It runs two or more gateways behind one Service,
with a PodDisruptionBudget, and writes their config file into a Secret.

It does not run NATS or create the streams and KV buckets the gateway
stores messages and sessions in. Install NATS with JetStream first, for
example with the [nats chart](https://github.com/nats-io/k8s/tree/main/helm/charts/nats),
and create the streams and buckets as described below.

The gateway itself is documented at
[docs.synadia.com/mq-gateway](https://docs.synadia.com/mq-gateway).

## Install

Give the cluster your `registry.synadia.io` credentials, which the
unlicensed image needs (see [Images and licensing](#images-and-licensing)),
and the gateway its NATS servers, a credential, and what to serve:

```sh
kubectl create secret docker-registry synadia-registry \
  --docker-server registry.synadia.io \
  --docker-username "$SYNADIA_REGISTRY_USERNAME" \
  --docker-password "$SYNADIA_REGISTRY_PASSWORD"
kubectl create secret generic mq-gateway-nats --from-file=nats.creds=gateway.creds
```

```yaml
# values.yaml
image:
  pullSecrets:
    - name: synadia-registry

nats:
  url: nats://nats.nats.svc.cluster.local:4222
  credentials:
    existingSecret: mq-gateway-nats

config:
  monitor:
    addr: ":8222"
  bindings:
    - { subjects: ["orders.>"], stream: ORDERS }
  mqtt:
    bindings: [ORDERS]
    retained: { bucket: MQTT_RETAINED }
    sessions: { bucket: MQTT_SESSIONS }
  amqp:
    bindings: [ORDERS]
    delivery-counts: { bucket: AMQP_COUNTS }
```

```sh
helm repo add synadia https://synadia-io.github.io/helm-charts
helm repo update synadia
helm upgrade --install mq-gateway synadia/mq-gateway -f values.yaml
```

MQTT clients connect to `mq-gateway:1883` and AMQP clients to
`mq-gateway:5672`. To reach the gateway from outside the cluster, set
`service.type: LoadBalancer`.

## Create the streams and buckets

The gateway never creates a stream or a bucket. Until those its config
names exist it refuses the clients that need them and logs `account's
startup check failed; trying again`; once they are created it serves them,
with no restart. Each pod stays ready meanwhile, since every replica would
fail the same way; `/healthz` names what is missing.

`mq-gateway generate` prints them as nats CLI commands, from the config the
chart wrote. Run it in a gateway pod, fill in the limits it asks for, and
run the script with the nats CLI, `NATS_URL` and `NATS_CREDS` naming a NATS
user allowed to create streams (`kubectl port-forward` reaches a NATS server
inside the cluster):

```sh
kubectl exec deploy/mq-gateway -- mq-gateway generate \
  --config /etc/mq-gateway/config/config.yaml --format nats-cli > provision.sh
bash provision.sh
kubectl exec deploy/mq-gateway -- mq-gateway check \
  --config /etc/mq-gateway/config/config.yaml
```

`--format nack` and `--format terraform` print NACK manifests and Terraform
resources instead. [Provision the streams and
buckets](https://docs.synadia.com/mq-gateway/how-to/provision-streams-and-buckets) explains each limit.

## Configuration mapping

Everything below `config` is written to the gateway's config file, so keys,
nesting and future settings work as they do in a standalone file (see the
[config file reference](https://docs.synadia.com/mq-gateway/reference/config-file)). The chart
fills in only what it manages, and refuses a value set both ways:

| Value | Written as |
| --- | --- |
| `nats.url` | `nats.url` |
| `nats.credentials.existingSecret` | `nats.creds`, the Secret's key mounted at `/etc/mq-gateway/nats/nats.creds` |
| `nats.tls.existingSecret` | `nats.tls`, the Secret's keys mounted under `/etc/mq-gateway/nats-tls` |
| `tls.existingSecret` | `tls`, the listeners' certificate, key and optional client CA, under `/etc/mq-gateway/tls` |
| `license.existingSecret` | `license.file`, the Secret's key mounted at `/etc/mq-gateway/license/license.jwt` |

Each pod's gateway id is its pod name, set as `MQG_ID`, since gateways
sharing a sessions bucket need distinct ids; `config.id` is refused. A
config must serve MQTT, AMQP or Kafka (an `mqtt`, `amqp` or `kafka` block,
even `{}`) and keep `monitor.addr`, whose `/readyz` and `/livez` are the
probes.

The pod and the Service expose one port per listener in `config.mqtt.listeners`,
`config.amqp.listeners` and `config.kafka.listeners`, or the protocol's default
(`1883`, `5672`, `9092`) for a block without listeners. A listener's `name` is
its port name, so it must be a valid Kubernetes port name; one without a name
is called `mqtt`, `amqp`, `kafka`, `mqtt-1` and so on. The health port is not
on the Service.

```yaml
config:
  mqtt:
    listeners:
      - { name: mqtt, addr: ":1883" }
      - { name: mqtt-ws, addr: ":8080", ws-path: /mqtt }
```

Every serving setting with a flag also has an `MQG_` variable, which
outranks the file. `extraEnv` sets them, and the variables an `env://`
location in the config reads, as a literal or a whole `valueFrom` body:

```yaml
config:
  nats:
    user: gateway
    password: env://NATS_PASSWORD
extraEnv:
  MQG_LOG_FORMAT: json
  NATS_PASSWORD:
    valueFrom:
      secretKeyRef:
        name: mq-gateway-nats
        key: password
```

## Images and licensing

| Values | Default image |
| --- | --- |
| No license | `registry.synadia.io/mq-gateway` |
| `license.existingSecret`, `config.license.token` or `config.license.file` | `registry.synadia.io/mq-gateway-licensed` |

The licensed image pulls from `registry.synadia.io` without credentials. It
serves only under a Synadia license that entitles MQ Gateway, so put the
license in a Secret:

```sh
kubectl create secret generic mq-gateway-license --from-file=license.jwt=license.jwt
```

```yaml
license:
  existingSecret: mq-gateway-license
```

The unlicensed image needs registry credentials: without a pull secret its
pods fail to start with `ImagePullBackOff`. Create one with the credentials
issued to you:

```sh
kubectl create secret docker-registry synadia-registry \
  --docker-server registry.synadia.io \
  --docker-username "$SYNADIA_REGISTRY_USERNAME" \
  --docker-password "$SYNADIA_REGISTRY_PASSWORD"
```

```yaml
image:
  pullSecrets:
    - name: synadia-registry
```

Set `image.tag` to pin a version and `image.registry` for a mirror; an
explicit `image.repository` overrides the licensed or unlicensed choice.

## High availability

Any gateway can serve any client: sessions, retained messages and stored
messages live in NATS. With `mqtt.sessions.bucket` in the config, a client
that reconnects to another replica resumes its session there. So the chart
runs two replicas by default, prefers to put them on different nodes
(`podAntiAffinity: soft`, or `hard` to require it) and spreads them over
zones, and its PodDisruptionBudget lets a drain take one at a time.

A rollout starts each new gateway and waits for its `/readyz` before it
stops an old one (`maxSurge: 1`, `maxUnavailable: 0`). In Kafka's pod mode
the gateways are a StatefulSet, which rolls differently: see [Kafka
clients](#kafka-clients). A config change changes the config Secret's
checksum on the pod template, so `helm upgrade` rolls the gateways; the
gateway reads its config only at start.

When a pod stops, its preStop hook runs `mq-gateway signal ldm`, which puts
the gateway into lame duck mode: it closes its listeners at once, then after
`ldm.grace-period` (10s) its connections, spread over the rest of
`ldm.duration` (2m), writing each session for another gateway to resume, and
exits. Its clients reconnect through the Service to the other replicas a few
at a time rather than all at once. The kubelet's SIGTERM is ignored
meanwhile, and `terminationGracePeriodSeconds` follows `ldm.duration`, plus
20 seconds, so the drain is not cut short. With `configSecret.existingSecret`
the chart cannot read the duration: set `terminationGracePeriodSeconds` if
it is not the default.

`/readyz` answers 503 from the moment the gateway starts to stop, and while
its NATS connections reconnect, so the Service stops routing to it. The
liveness probe is `/livez`, which fails only when the process stops
answering.

## Kafka clients

With a `kafka` block in the config, the gateway serves Kafka clients, on
`:9092` when the block lists no listeners. A Kafka client connects to its
bootstrap address once, then to the brokers that Metadata lists: each
listener's `advertise` address. Gateways that advertise one address are one
broker, and gateways that each advertise their own are one broker each.

`kafka.advertise` sets the address of each listener without its own
`advertise`:

| `kafka.advertise` | Each gateway advertises | Clients see | Gateways run as |
| --- | --- | --- | --- |
| `service` (default) | The Service, `<fullname>.<namespace>.svc:<port>` | One broker. The Service picks a gateway for each connection | A Deployment |
| `pod` | Its pod, `<pod>.<fullname>-pods.<namespace>.svc:<port>` | One broker per gateway, with partitions spread across them | A StatefulSet, with a headless Service `<fullname>-pods` |

Clients bootstrap from the Service, `<fullname>.<namespace>.svc:9092`, in
both modes. These values serve the topic `orders` with each gateway as a
broker:

```yaml
config:
  bindings:
    - { subjects: ["orders.>"], stream: ORDERS }
  kafka:
    bindings: [ORDERS]
    topics:
      - { name: orders, partitions: 3 }
    groups: { bucket: KAFKA_GROUPS }
kafka:
  advertise: pod
```

In service mode a client sends all its partitions through one gateway. In
pod mode it connects to the gateway that leads each partition, so one
client's load spreads across the gateways. Pod mode needs more:

- The gateway user needs publish and subscribe on `$MQG.kafka.brokers`,
  where the gateways find each other. `mq-gateway generate` includes it.
  Without it, each gateway lists only itself.
- A pod keeps its name, and so its broker, across restarts.
- A rollout replaces one pod at a time: it stops the pod, waits for its
  drain (`ldm.duration`, 2m by default) and starts its replacement. The
  rollout takes about that long per replica, with one gateway fewer
  meanwhile.
- Switching mode on a running release replaces the Deployment with a
  StatefulSet, or back, and so every gateway. Do it in a maintenance
  window.

`tls.existingSecret` covers the Kafka listeners too, and clients then use
`SSL` or `SASL_SSL`. The certificate must name the Service,
`<fullname>.<namespace>.svc`, in pod mode also
`*.<fullname>-pods.<namespace>.svc`, and any address a listener sets in its
own `advertise`.

A listener that sets its own `advertise` keeps it, as one behind a load
balancer does. Clients outside the cluster bootstrap on its port and see one
broker at the load balancer's address:

```yaml
service:
  type: LoadBalancer
config:
  kafka:
    listeners:
      - { name: kafka, addr: ":9092" }
      - { name: kafka-ext, addr: ":9094", advertise: "kafka.example.com:9094" }
```

The load balancer exposes every listener, `9092` too, whose clients are
sent on to an address that resolves only inside the cluster. The chart
gives no gateway an address of its own outside the cluster.

## Existing config Secret

To manage the whole config file yourself, put it in a Secret and set
`configSecret.existingSecret`. The chart cannot read it, so it changes
nothing in it: the file names its NATS servers, and the paths above for any
credential, TLS or license Secret you still mount through the chart. Name
its listeners and health port so the pod and Service expose them, and set
`image.repository: mq-gateway-licensed` if it carries a license:

```yaml
configSecret:
  existingSecret: mq-gateway-config
  key: config.yaml
  listeners:
    - { name: mqtt, port: 1883 }
    - { name: kafka, port: 9092, kafka: true }
  monitorPort: 8222
```

Each Kafka listener in the file sets its own `advertise`. In pod mode the
chart sets `KAFKA_ADVERTISE_<NAME>` in each pod to the pod's address for
each listener marked `kafka: true`, with the name in upper case and `-` as
`_`. The file reads it with `advertise: env://KAFKA_ADVERTISE_KAFKA`.

The pods do not restart when that Secret changes:
`kubectl rollout restart deployment/mq-gateway` applies it, or
`statefulset/mq-gateway` in pod mode.

## Secrets

The generated config is a Kubernetes Secret because it may hold credentials.
Kubernetes Secrets are not encrypted unless the cluster encrypts them at
rest, and values passed to Helm are kept in its release history. Reference
Secrets you manage (`nats.credentials`, `license`, `extraEnv` with
`secretKeyRef`) rather than putting credentials in values.

A `creds` file is read again on every NATS reconnect, so a rotated
credentials Secret needs no restart: the gateway presents it the next time
it reconnects. A license is read at start: restart the deployment after
replacing it.

## Security context

The pod runs as the image's unprivileged user 65532 with `runAsNonRoot`, a
read-only root filesystem, no capabilities and no privilege escalation. The
gateway keeps nothing on disk and calls no Kubernetes API, so the pod mounts
no ServiceAccount token.
