# User guide

The `kubectl` commands below use the copy in `./bin`. Run them from the project root.

## Train, deploy and roll back

```bash
./poc.sh train v1
./poc.sh serve v1

REG_C=0.5 ./poc.sh train v2    # lower C means stronger regularisation (default 1.0)
./poc.sh serve v2
./poc.sh serve v1              # roll back
```

A version can be trained only once. Names use lowercase letters, digits and dashes, up to
30 characters.

To see which version is live, and its metrics:

```bash
alias kp='bin/kubectl --context kind-kubeflow-poc -n ml-poc'
kp get isvc iris -o jsonpath='{.spec.predictor.model.storageUri}{"\n"}'
kp exec deploy/iris-predictor -- cat /mnt/models/metrics.json
```

## Call the model

`./poc.sh predict` handles the connection for you. To call the API yourself, keep this
running in one terminal (it needs the `kp` alias above):

```bash
kp port-forward svc/iris-predictor 8080:80
```

Then, in another:

```bash
curl -H 'Content-Type: application/json' \
  -d '{"instances": [[5.1, 3.5, 1.4, 0.2]]}' \
  http://localhost:8080/v1/models/iris:predict
# {"predictions":[0]}
```

| Endpoint | Purpose |
|---|---|
| `GET /v1/models/iris` | Readiness of the model |
| `POST /v1/models/iris:predict` | Predict, v1 format: `{"instances": [...]}` |
| `POST /v2/models/iris/infer` | Predict, v2 (Open Inference Protocol) format |

Each instance is four numbers in centimetres, in this order: sepal length, sepal width,
petal length, petal width. The result is `0` (setosa), `1` (versicolor) or `2` (virginica).

## Change the model

Edit `training/train.py`, then train and serve a new version. Your code must:

1. Save exactly one `.joblib`, `.pkl` or `.pickle` file in `$MODEL_DIR`.
2. Save an object with a scikit-learn style `predict` method. Keep preprocessing inside a
   pipeline so that callers can send raw values.
3. Exit with a non-zero code if the model should not be deployable.

| To change | Edit |
|---|---|
| The accuracy threshold | Add a `MIN_ACCURACY` entry to `env` in `training/trainjob.yaml` |
| Training CPU and memory | `training/runtime.yaml`, applied on the next `train` |
| Serving CPU and memory | `serving/runtime.yaml`, then run `./poc.sh up`; KServe restarts the predictor by itself |
| Python packages | Use an image with those packages in **both** runtime files |

## Troubleshooting

Start with `./poc.sh status`, then:

| Symptom | What to do |
|---|---|
| `Docker is not running or you are not in the docker group` | Start Docker, or run `sudo usermod -aG docker $USER` and log in again |
| `up` times out waiting for a deployment | Images may still be downloading. Run `./poc.sh up` again; it continues where it stopped |
| `accuracy ... is below 0.9; model not saved` | Expected for a poor model. Change the settings and train a new version |
| `port-forward failed` | The port is in use: `PORT=9090 ./poc.sh predict` |
| `predict` returns error 500 | The request is malformed. Check for an `instances` list with four numbers per row |
| A pod stays `Pending` or restarts | `kp describe pod <name>`, and check free memory and disk |
| `serve` never becomes ready | `kp describe isvc iris` and `kp logs deploy/iris-predictor` |

Controller logs:

```bash
bin/kubectl -n kubeflow-system logs deploy/kubeflow-trainer-controller-manager
bin/kubectl -n kserve logs deploy/kserve-controller-manager
```

## Clean up

```bash
./poc.sh down    # deletes the cluster and all models
```

This leaves the downloaded node image (about 900 MB). `docker image prune -a` removes it,
along with **every other** image on the machine that no container is using.
