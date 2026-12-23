# API d’analyse de sentiment

L’application utilise FastAPI pour analyser des avis de films en français. Elle renvoie le sentiment, la confiance et la version du modèle. Chaque prédiction est enregistrée dans PostgreSQL avec Docker Compose ou Kubernetes.

Mini-projet de M1 IA & Data Computing, INSA Hauts-de-France / UPHF. Les deux modèles scikit-learn sont fournis dans [models/](models/). Ils ont été entraînés sur les avis [Allociné](https://huggingface.co/datasets/tblard/allocine).

## 1. Démarrer avec Docker Compose

Installez Git et démarrez Docker Desktop avec Compose v2. Clonez le dépôt puis lancez les commandes depuis sa racine. Le premier démarrage nécessite une connexion Internet pour télécharger les images et les dépendances.

```sh
git clone https://github.com/Skyforrr/tp-cloud.git
cd tp-cloud
```

À la première installation, copiez [.env.example](.env.example) dans `.env` avec `cp -n .env.example .env` sous macOS ou Linux, ou `Copy-Item .env.example .env` sous PowerShell. Remplacez `changeme` dans `.env` par un mot de passe aléatoire composé de lettres et de chiffres, par exemple la sortie de `openssl rand -hex 24`. Gardez ce fichier local. PostgreSQL réutilise les identifiants choisis lors de la création du volume.

```sh
docker compose config --quiet
docker compose up --build --wait
docker compose ps
docker images sentiment-api:dev
docker compose exec api id -u
```

Les deux services doivent afficher `healthy`. Vérifiez que l’image de l’API fait moins de 800 Mo et que le processus utilise l’UID `10001`. Le [Dockerfile](Dockerfile) installe les dépendances dans une première étape et copie l’environnement Python, l’application et les modèles dans l’image finale. [Compose](compose.yaml) attend que PostgreSQL 16 soit prêt pour lancer l’API.

Essayez [la page de test](http://localhost:8000) ou [la documentation interactive](http://localhost:8000/docs). Sous macOS et Linux, ces commandes vérifient la base, soumettent un avis et retrouvent la dernière prédiction.

```sh
curl -fsS http://localhost:8000/health
curl -fsS http://localhost:8000/predict \
  -H 'Content-Type: application/json' \
  -d '{"text":"Un film magnifique, je le recommande !"}'
curl -fsS 'http://localhost:8000/history?limit=1'
```

Sous PowerShell, utilisez par exemple cette commande pour la prédiction.

```powershell
Invoke-RestMethod -Method Post -Uri http://localhost:8000/predict -ContentType 'application/json' -Body '{"text":"Un film magnifique, je le recommande !"}'
```

Avec le modèle par défaut, vérifiez que `label` vaut `positif`, que le score `confidence` est compris entre 0 et 1 et que `model_version` vaut `v1`. Pour tester le second modèle, remplacez `MODEL_VERSION=v1` par `MODEL_VERSION=v2` dans `.env` et relancez `docker compose up --wait`.

Arrêtez les services avec `docker compose down`. Le volume `pgdata` conserve l’historique pour le prochain `docker compose up --wait`. En cas de problème, consultez `docker compose logs api db`.

## 2. Vérifier le code et publier l’image

Le groupe travaille en **trunk-based development**. Créez une branche courte par tâche à partir de `main`, ouvrez une pull request vers `main` et attendez la réussite du contrôle **Vérifications (lint, format, tests, Docker)** avant de fusionner.

Le [workflow GitHub Actions](.github/workflows/ci.yml) exécute Ruff, pytest et la construction Docker à chaque push de branche et pour les pull requests vers `main`. Trivy bloque le pipeline si l’image contient une vulnérabilité `HIGH` ou `CRITICAL` pour laquelle un correctif est disponible.

| Événement après validation | Tags publiés sur `ghcr.io/skyforrr/tp-cloud` |
|---|---|
| Push sur `main` après fusion | `sha-<SHA complet du commit>` et `latest` |
| Push d’un tag Git commençant par `v` | `sha-<SHA complet du commit>` et le tag Git, par exemple `v1.0.0` |

Pour publier une version, un membre disposant des droits d’écriture choisit un nom de version disponible et cible le commit validé de `main`. Exemple pour une première version, à adapter si ce tag existe déjà.

```sh
git fetch origin --tags
git tag v1.0.0 origin/main
git push origin refs/tags/v1.0.0
```

Dans GitHub, vérifiez **Actions → CI/CD → Publier sur GHCR**, puis **Packages → tp-cloud**. Le job utilise le `GITHUB_TOKEN` fourni par Actions avec la permission `packages: write`. Pour reproduire la protection dans une copie du dépôt, activez les pull requests obligatoires et le contrôle de vérification ci-dessus dans les règles de `main`.

### Rejouer les tests en local

Installez Python 3.12. Depuis la racine, créez un environnement virtuel et activez-le. Sous PowerShell, utilisez `py -3.12 -m venv .venv` puis `.venv\Scripts\Activate.ps1`. Sous macOS ou Linux, utilisez les commandes suivantes.

```sh
python3.12 -m venv .venv
source .venv/bin/activate
```

Une fois l’environnement actif, exécutez les mêmes vérifications Python que dans la CI. Les tests utilisent une base SQLite temporaire.

```sh
python -m pip install -r requirements-dev.txt
python -m ruff check .
python -m ruff format --check .
python -m pytest -q
```

Pour lancer l’API seule en développement, libérez le port 8000 puis exécutez `python -m uvicorn app.main:app --reload`. La base locale par défaut est `predictions.db`.

## 3. Déployer sur Kubernetes

Suivez [le guide Kubernetes](KUBERNETES.md) pour activer le cluster Docker Desktop avec kubeadm, construire l’image locale `sentiment-api:k8s`, créer le Secret PostgreSQL et appliquer les [manifestes](k8s/). Ce déploiement utilise son propre stockage. Le Service expose les deux réplicas sur [localhost:8080](http://localhost:8080).

Vérifiez que le Deployment de l’API affiche `2/2`, que le volume PostgreSQL est `Bound` et que [la route de santé](http://localhost:8080/health) indique `"database":"up"`. Le guide explique comment suivre les réponses HTTP pendant le remplacement d’un pod.

## 4. Superviser avec Grafana Cloud

Une fois le cluster prêt, suivez [le guide de supervision](monitoring/README.md) dans Bash ou Zsh. Il détaille la création du Secret Grafana, l’installation d’Alloy avec Helm, l’import du [dashboard](monitoring/dashboard.json) et la configuration de [l’alerte](monitoring/predict-errors.promql).

Alloy collecte les métriques de l’API et du cluster. Le tableau de bord suit la disponibilité, les performances, les ressources des pods, les versions du modèle, la confiance et la répartition des avis. La règle se déclenche quand le taux de réponses 5xx de `POST /predict`, calculé sur deux minutes, dépasse 5 % pendant cinq minutes. Le guide inclut une simulation d’erreurs et le retour au fonctionnement normal.

## 5. Architecture de production

La note d’architecture du rapport présente le déploiement local, la cible proposée avec Cloud Run et Cloud SQL à Paris, les coûts mensuels estimés et les limites de la solution.

## Référence de l’API

L’application lit ces variables au démarrage. Compose construit `DATABASE_URL` à partir de `POSTGRES_USER`, `POSTGRES_PASSWORD` et `POSTGRES_DB`. Kubernetes utilise le Secret et la [ConfigMap](k8s/configmap.yaml).

| Variable | Valeur par défaut en local | Usage |
|---|---|---|
| `MODEL_VERSION` | `v1` | Version du modèle chargé, `v1` ou `v2` |
| `MODELS_DIR` | `models` | Dossier des modèles |
| `DATABASE_URL` | `sqlite:///./predictions.db` | Connexion à la base de données |
| `FAULT_ERROR_RATE` | `0` | Proportion de prédictions en erreur simulée, par exemple `0.3` pour 30 % |
| `FAULT_LATENCY_MS` | `0` | Délai ajouté à chaque prédiction, en millisecondes |

| Route | Ce qu'elle fait |
|---|---|
| `POST /predict` | Analyse un avis de 3 à 5 000 caractères au format `{"text": "..."}` |
| `GET /history?limit=10` | Les dernières prédictions enregistrées |
| `GET /health` | Répond `200` si l'application **et** la base fonctionnent, `503` sinon |
| `GET /health/live` | Répond `200` tant que l'application tourne, sans regarder la base |
| `GET /metrics` | Les métriques, au format Prometheus |
| `GET /` | La page web de test |

| Métrique sur `/metrics` | Type | Ce qu'elle compte |
|---|---|---|
| `http_requests_total` | compteur | Les requêtes, par route et code de réponse |
| `http_request_duration_seconds` | histogramme | Le temps de réponse, par route |
| `predictions_total` | compteur | Les prédictions, par version du modèle et par résultat |
| `prediction_confidence` | histogramme | La confiance des prédictions, par version du modèle |
| `model_info` | jauge | Le modèle chargé, avec sa précision |
