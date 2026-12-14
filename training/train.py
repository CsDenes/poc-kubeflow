"""Train an iris classifier and save it where KServe can load it."""
import json
import os
import sys
from pathlib import Path

import joblib
import sklearn
from sklearn.datasets import load_iris
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score
from sklearn.model_selection import train_test_split
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

out = Path(os.environ["MODEL_DIR"])
c = float(os.environ.get("REG_C", "1.0"))
min_accuracy = float(os.environ.get("MIN_ACCURACY", "0.9"))

X, y = load_iris(return_X_y=True)
X_train, X_test, y_train, y_test = train_test_split(
    X, y, test_size=0.2, random_state=42, stratify=y
)

# Scaling is part of the saved pipeline, so callers send raw measurements.
model = make_pipeline(StandardScaler(), LogisticRegression(C=c, max_iter=500))
model.fit(X_train, y_train)

accuracy = accuracy_score(y_test, model.predict(X_test))
metrics = {"accuracy": round(accuracy, 4), "C": c, "sklearn": sklearn.__version__}
print("metrics:", json.dumps(metrics), flush=True)

if accuracy < min_accuracy:
    sys.exit(f"accuracy {accuracy:.4f} is below {min_accuracy}; model not saved")

out.mkdir(parents=True, exist_ok=True)
(out / "metrics.json").write_text(json.dumps(metrics))
joblib.dump(model, out / "model.joblib")
print("saved:", out / "model.joblib")
