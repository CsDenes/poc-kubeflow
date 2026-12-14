# Architecture

## Components

Solid arrows are actions or data. Dotted arrows show which controller manages what.

```mermaid
flowchart TB
    user([User]) --> cli[poc.sh]

    subgraph host[Linux host with Docker]
        cli
        subgraph kind[kind cluster: kubeflow-poc]
            subgraph control[Platform]
                trainer[Kubeflow Trainer<br/>kubeflow-system]
                jobset[JobSet controller<br/>kubeflow-system]
                kserve[KServe controller<br/>kserve]
                cert[cert-manager<br/>cert-manager]
            end
            subgraph ml[Namespace: ml-poc]
                code[ConfigMap train-code<br/>train.py]
                tjob[TrainJob<br/>iris-version]
                tpod[Training pod]
                pvc[(PVC model-store<br/>iris/version)]
                isvc[InferenceService<br/>iris]
                spod[Predictor pod<br/>sklearnserver]
                svc[Service<br/>iris-predictor]
            end
        end
    end

    cli -->|train| tjob
    cli -->|serve| isvc
    cli -->|predict, via port-forward| svc
    tjob --> tpod
    code -->|mounted| tpod
    tpod -->|model.joblib, metrics.json| pvc
    pvc -->|mounted read-only| spod
    isvc --> spod
    svc --> spod

    trainer -.-> tjob
    jobset -.-> tpod
    kserve -.-> isvc
    cert -.->|webhook certificate| kserve
```

| Component | Version | Role |
|---|---|---|
| kind / Kubernetes | v0.33.0 / v1.35.8 | Single-node cluster inside one Docker container |
| Kubeflow Trainer | v2.4.0 | Turns a `TrainJob` into a JobSet |
| JobSet | v0.13.0 | Turns the JobSet into a Kubernetes Job and its pod |
| KServe | v0.21.0 | Turns an `InferenceService` into a Deployment and Service |
| cert-manager | v1.21.3 | Issues the certificate for KServe's webhooks |

## Training flow

```mermaid
sequenceDiagram
    actor U as User
    participant P as poc.sh
    participant T as Kubeflow Trainer
    participant J as Training pod
    participant V as PVC model-store

    U->>P: train v2
    P->>P: Reject v2 if it already exists
    P->>T: Update train.py, create TrainJob iris-v2
    T->>J: Start pod (via JobSet and Job)
    J->>J: Train and measure accuracy
    alt accuracy is at least 0.9
        J->>V: Write iris/v2/model.joblib and metrics.json
        J-->>T: Exit 0
        T-->>P: Complete
    else accuracy is below 0.9
        J-->>T: Exit 1, nothing saved
        T-->>P: Failed
    end
    P-->>U: Logs and result
```

The `TrainJob` holds only what changes per run: the version and the hyperparameter. The
image, command, resources and volumes come from the `TrainingRuntime` named `sklearn`.

## Serving flow

```mermaid
sequenceDiagram
    actor U as User
    participant P as poc.sh
    participant K as KServe
    participant S as Predictor pod
    participant V as PVC model-store

    U->>P: serve v2
    P->>P: Check that training of v2 completed
    P->>K: Apply InferenceService (pvc://model-store/iris/v2)
    K->>S: Roll out a new pod
    V-->>S: Mount iris/v2 read-only at /mnt/models
    S->>S: Load model.joblib
    K-->>P: Ready, old pod removed
    U->>P: predict
    P->>S: POST /v1/models/iris:predict
    S-->>U: {"predictions":[0,1,2]}
```

Every version has its own folder, so rolling back just points the `InferenceService` at an
older one. The old pod keeps running until the new one is ready.

## Design decisions

| Decision | Reason |
|---|---|
| Trainer and KServe only, not full Kubeflow | The full platform does not fit on a machine with 4 GB of RAM |
| KServe Standard mode | Uses plain Deployments, so Knative and Istio are not needed. The cost is no scale-to-zero |
| Same image for training and serving | Both sides run scikit-learn 1.5.2, so a saved model always loads. It also saves disk |
| `train.py` in a ConfigMap | Code changes need no image build or registry |
| Models on a PVC | No object store to run. It works because the cluster has one node |
| Accuracy check inside training | A poor model is never saved, and `poc.sh serve` refuses its version |

## Limits and what production would need

| In this PoC | In production |
|---|---|
| Node-local volume, deleted with the cluster | Object storage such as `s3://` or `gs://` |
| Access by port-forward, no authentication or TLS | An ingress or gateway with both |
| One replica, no autoscaling | Several replicas and an autoscaler |
| Manual `train` then `serve` | A pipeline (for example Kubeflow Pipelines) and GitOps |
| Versions are folder names | A model registry |
| No monitoring | Metrics, alerts and drift detection |
