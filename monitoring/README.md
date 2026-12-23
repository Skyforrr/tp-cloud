# Étape 4 — Observabilité avec Grafana Cloud

Alloy relève `/metrics` sur les deux réplicas de l’API, vérifie `/health` via le Service et relève le CPU et la mémoire des pods depuis le kubelet. Il envoie ces métriques à Grafana Cloud par HTTPS avec Prometheus remote write. La configuration ne collecte que les séries utilisées pour le projet.

## 1. Préparer Grafana Cloud et Kubernetes

- Créez une stack Grafana Cloud gratuite pour le groupe, dans une région européenne.
- Dans **Connections → Hosted Prometheus metrics**, récupérez l’URL complète de remote write (elle finit par `/api/prom/push`), l'identifiant de l’instance Metrics et un jeton limité à `metrics:write` pour la stack.
- Dans Docker Desktop, cliquez sur **Kubernetes → Create cluster**, sélectionnez **kubeadm**, puis cliquez sur **Create**. Sur les anciennes versions, ouvrez **Settings → Kubernetes → Enable Kubernetes → Apply & restart**.
- Attendez le démarrage, puis lancez `kubectl --context docker-desktop get nodes`. Le nœud doit afficher `Ready`.
- Si l’API ou PostgreSQL doit être déployé, suivez le [guide de l’étape 3](../KUBERNETES.md). Installez Helm si nécessaire.

Ces commandes doivent afficher deux réplicas de l’API prêts et une réponse du Service local :

```sh
kubectl --context docker-desktop -n tp-cloud-sentiment get deployments,services
curl -fsS http://localhost:8080/health
```

## 2. Déployer Alloy

Sur macOS ou Linux, collez ce bloc dans votre terminal. Saisissez les trois valeurs quand il les demande. Le jeton est masqué et transmis au Secret sans figurer dans l’historique des commandes.

```sh
(
  set -e
  set -o pipefail
  printf 'URL de remote write : '
  IFS= read -r grafana_url
  printf 'Identifiant Metrics : '
  IFS= read -r grafana_user
  printf 'Jeton metrics:write : '
  IFS= read -rs grafana_token
  printf '\n'
  test -n "$grafana_url" && test -n "$grafana_user" && test -n "$grafana_token" || exit 1

  printf 'GRAFANA_PROMETHEUS_URL=%s\nGRAFANA_PROMETHEUS_USER=%s\nGRAFANA_PROMETHEUS_TOKEN=%s\n' \
    "$grafana_url" "$grafana_user" "$grafana_token" |
    kubectl --context docker-desktop -n tp-cloud-sentiment create secret generic grafana-cloud-metrics \
      --from-env-file=/dev/stdin --dry-run=client -o yaml |
    kubectl --context docker-desktop -n tp-cloud-sentiment apply --server-side -f -
)
```

Alloy utilise un seul pod, sans composants supplémentaires de la suite Kubernetes Monitoring. Pour lire les ressources du cluster, son compte de service peut lister les nœuds et lire les métriques du kubelet. La vérification du certificat du kubelet est désactivée pour le cluster local Docker Desktop, qui peut servir un certificat autosigné. La connexion à Grafana Cloud conserve la vérification TLS.

```sh
kubectl --context docker-desktop apply -f monitoring/alloy-rbac.yaml
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update grafana
helm --kube-context docker-desktop --namespace tp-cloud-sentiment upgrade --install alloy grafana/alloy \
  --version 1.16.0 -f monitoring/alloy-values.yaml \
  --set-file alloy.configMap.content=monitoring/config.alloy --wait --timeout 5m
```

Si vous changez le Secret ou la configuration Alloy après installation, appliquez la mise à jour et redémarrez Alloy avec `kubectl --context docker-desktop -n tp-cloud-sentiment rollout restart deployment/alloy`. En cas de problème, lisez ses logs avec `kubectl --context docker-desktop -n tp-cloud-sentiment logs deployment/alloy --tail=80`.

## 3. Afficher les KPI

Dans Grafana **Explore**, choisissez la source Prometheus hébergée de la stack. Après environ une minute, vérifiez l’arrivée des séries avec ces requêtes, séparément :

```promql
up{cluster="tp-cloud-local",job="sentiment-api"}
probe_success{cluster="tp-cloud-local",job="sentiment-health"}
pod_memory_working_set_bytes{cluster="tp-cloud-local",job="sentiment-pods"}
```

Attendez deux séries `up` à 1 pour l’API, une sonde `probe_success` à 1 et de la mémoire par pod. Puis, dans **Dashboards → New → Import**, importez [dashboard.json](dashboard.json) et sélectionnez la même source Prometheus.

- **Technique** — latence p95 et taux de 5xx de `POST /predict`, disponibilité du Service sur `GET /health`, CPU et mémoire par pod.
- **Machine learning** — confiance moyenne et répartition des prédictions par version du modèle. Avec le déploiement initial, seule la version `v1` apparaît.
- **Métier** — nombre de prédictions et part d’avis positifs sur la période choisie.

Les graphes liés à `/predict` ont besoin de trafic et d’au moins deux collectes. Si vous avez tout juste démarré, comptez deux minutes avec quelques requêtes avant de les lire.

## 4. Configurer l’alerte

1. Dans **Alerts & IRM → Alerting → Contact points**, créez un point de contact email pour votre groupe.
2. Dans **Alert rules**, créez une règle Grafana nommée **API sentiment — erreurs 5xx > 5 %**. Sélectionnez la source Prometheus de la stack et collez [la requête PromQL](predict-errors.promql) en mode **Code**, avec le type **Instant**.
3. Définissez la condition **Is above 5** (la requête renvoie une valeur de 0 à 100). Si l’éditeur est en mode avancé, configurez l’expression **Threshold** avec la requête A en entrée et choisissez cette expression comme condition d’alerte.
4. Choisissez un groupe évalué chaque minute et un **Pending period** de **5m**. Réglez **No data** sur **Normal** pour cette alerte de taux, qui nécessite du trafic. Sélectionnez votre point de contact et enregistrez.

## 5. Déclencher l’alerte et prendre les captures

Dans un premier terminal, lancez des requêtes vers l’API de votre cluster local. Ce bloc affiche l’heure et le statut HTTP. Laissez-le tourner au moins deux minutes pour établir la référence :

```sh
while true; do
  printf '%s ' "$(date +%T)"
  curl -sS --max-time 3 -o /dev/null -w 'HTTP %{http_code}\n' \
    -H 'Content-Type: application/json' \
    -d '{"text":"Un film magnifique, je le recommande !"}' \
    http://localhost:8080/predict
  sleep 1
done
```

Dans un deuxième terminal, sur le cluster local du TP, activez 30 % d’erreurs simulées :

```sh
kubectl --context docker-desktop -n tp-cloud-sentiment set env deployment/sentiment-api FAULT_ERROR_RATE=0.30
kubectl --context docker-desktop -n tp-cloud-sentiment rollout status deployment/sentiment-api --timeout=180s
```

Continuez le trafic jusqu’à voir le taux monter sur le dashboard puis la règle passer de **Pending** à **Alerting**. Prévoyez environ huit minutes après le redéploiement. Capturez le dashboard, l’état de l’alerte et la notification pour le rapport.

Retirez ensuite la surcharge pour retrouver la valeur `0` définie dans la ConfigMap :

```sh
kubectl --context docker-desktop -n tp-cloud-sentiment set env deployment/sentiment-api FAULT_ERROR_RATE-
kubectl --context docker-desktop -n tp-cloud-sentiment rollout status deployment/sentiment-api --timeout=180s
```

Laissez le trafic quelques minutes pour voir le taux revenir à zéro et l’alerte à **Normal**, puis arrêtez la boucle avec `Ctrl+C`.
