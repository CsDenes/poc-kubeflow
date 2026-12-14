# Kubeflow PoC: train and serve a model on kind

Trains a scikit-learn iris classifier with **Kubeflow Trainer** and serves it over
HTTP with **KServe**, on a local single-node Kubernetes cluster.

```mermaid
flowchart LR
    user([You]) -->|poc.sh train| job[TrainJob<br/>Kubeflow Trainer]
    job -->|saves model| store[(Model volume<br/>iris/version)]
    user -->|poc.sh serve| isvc[InferenceService<br/>KServe]
    store -->|mounted read-only| isvc
    user -->|poc.sh predict| isvc
```

## Quick start

You need Linux x86_64, `git`, `curl`, Docker (with your user in the `docker` group),
about 4 GB of RAM and 4 GB of free disk. The script downloads `kind`, `kubectl` and
`helm` into `./bin`.

```bash
./poc.sh all      # create the cluster, train, serve and predict
```

The last lines should be:

```
{"predictions":[0,1,2]}
(0=setosa 1=versicolor 2=virginica)
```

Creating the cluster took about 5 minutes on a 2-CPU machine; training and serving took
about 1 minute. Delete everything, including the models, with `./poc.sh down`.

## Commands

| Command | What it does |
|---|---|
| `./poc.sh up` | Create the cluster and install the components; safe to re-run |
| `./poc.sh train [version]` | Train a model; the version defaults to a timestamp |
| `./poc.sh serve [version]` | Deploy a trained version; defaults to the latest |
| `./poc.sh predict [json]` | Send a prediction request |
| `./poc.sh status` | Show training runs, the service and pods |
| `./poc.sh down` | Delete the cluster and all models |

## Documentation

- [Architecture](docs/architecture.md): components, diagrams and design decisions
- [User guide](docs/guide.md): retraining, rollback, the prediction API, changing the model, troubleshooting

## Project layout

| Path | Purpose |
|---|---|
| `poc.sh` | All commands and pinned versions |
| `cluster/` | kind config, Kubeflow Trainer overlay, KServe Helm values |
| `training/` | Training code, reusable `TrainingRuntime`, `TrainJob` template, model volume |
| `serving/` | KServe `ServingRuntime` and `InferenceService` template |

## Scope

This installs two parts of the Kubeflow ecosystem, not the whole platform: there is no
Dashboard, Pipelines, Notebooks or Katib. It is for local testing only. See
[what production would need](docs/architecture.md#limits-and-what-production-would-need).
