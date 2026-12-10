# FitLife Digital — Cloud Infrastruktur, Sikkerhed, Resiliens & Observability

Samlet cloud- og containerarkitektur for **FitLife Digital PoC** bygget efter principperne for **løs kobling**, **forsvar i dybden (Defense in Depth)**, **resiliens & horisontal skalering**, **centraliseret observability** og **Infrastructure as Code (Azure Bicep & Docker Compose)**.

---

## Arkitektur- og kvalitetsprincipper i stakken

| Område | Konkret implementering i FitLife Digital |
| :--- | :--- |
| **Løs kobling & DDD** | 5 selvstændige microservices med **Database-per-Service** (2 separate PostgreSQL 17-databaser), Anti-Corruption Layer mod 2012-medlemssystemet og asynkron hændelsesdrevet kommunikation via **RabbitMQ** (`MedlemBlevInaktiv`). |
| **Sikkerhed (Defense in Depth)** | **Nginx TLS 1.2/1.3 HTTPS** reverse proxy med HSTS & security headers → **YARP API-Gateway** med central JWT-forvalidering (`jwt-required`) → domænespecifikke JWT-roller (`trainer`, `member`, `service`) i microservices → **HashiCorp Vault** (`secret/fitlife`) til hemmeligheder → **5 segmenterede Docker-netværk** (herunder `internal: true` på begge database-netværk) og non-root containere (`UID 1654`). |
| **Resiliens & Skalering** | **`member-service` kører i 2 aktive replikaer** (`expose: 8080`, ingen direkte host-portbinding) med DNS load-balancing og PostgreSQL advisory-lock (`pg_advisory_lock`) for idempotent opstart ($A = 1 - (1 - A_1)^2$). **Nginx passiv circuit breaker** (`max_fails=2 fail_timeout=10s`), **YARP rate limiting & timeouts**, **Polly v8** (Timeout + Exponential Retry + Circuit Breaker) mod 2012-systemet, EF Core `EnableRetryOnFailure()` og Docker `healthcheck` på samtlige containere. |
| **Observability (Logs & Metrics)** | **Loki + Promtail + Grafana** opsamler automatisk strukturerede JSON-logs fra alle containere. **`X-Correlation-ID`** genereres i `ApiGateway`, propageres gennem alle HTTP-kald og kan søges direkte frem i det forudkonfigurerede Grafana-dashboard. `GET /status` giver samlet realtids-overvågning af alle 10 komponenter. |
| **CI/CD & IaC** | **Azure Bicep** (`azure/main.bicep`) provisionerer VNet, Least-Privilege NSG, Static IP med DNS-navn og Ubuntu 24.04 VM. **GitHub Actions** (`cd-images.yml`) bygger semantisk versionerede images (`1.1.0`) til GitHub Container Registry (`ghcr.io/fitlifedigital/*`), så produktions-VM'en trækker færdige images via `docker-compose.prod.yml` uden kildekode på serveren. |

---

## Deployment- & Netværksdiagram (til Afsnit 4 i rapporten)

```mermaid
flowchart TB
    Client["Klient / Browser / Postman"]

    subgraph AzureVM["Azure Ubuntu 24.04 VM (provisioneret med Azure Bicep IaC)"]
        subgraph EdgeNet["edge-net (Offentligt indgangslag)"]
            NGINX["nginx<br/>TLS 1.2/1.3 HTTPS (:443) + Passiv Circuit Breaker"]
            FE["frontend<br/>Blazor Web App"]
            GW["api-gateway<br/>YARP + Central JWT + Rate Limit + X-Correlation-ID (:8000)"]
        end

        subgraph MicroNet["microservices-net (Kun expose :8080 — lukket mod internettet)"]
            ID["identity-service<br/>JWT IDP"]
            MS1["member-service #1<br/>Replika 1 (Polly + ACL)"]
            MS2["member-service #2<br/>Replika 2 (Polly + ACL)"]
            AS["activity-service<br/>Aktivitet &amp; 14-dages regel"]
            FS["followup-service<br/>Opfølgning &amp; Skub"]
            TP["trainingplan-service<br/>Træningsplan &amp; Pause"]
            MQ[["rabbitmq<br/>Message Broker (:5672)"]]
            VAULT["vault<br/>HashiCorp Vault Secrets (:8200 localhost)"]
        end

        subgraph MemberDataNet["member-data-net (internal: true)"]
            MDB[("member-db<br/>PostgreSQL 17")]
        end

        subgraph PlanDataNet["trainingplan-data-net (internal: true)"]
            TPDB[("trainingplan-db<br/>PostgreSQL 17")]
        end

        subgraph ObsNet["observability-net (Centraliseret Logging)"]
            PROM["promtail<br/>Docker Log Collector"]
            LOKI[("loki<br/>Log Aggregation (:3100 localhost)")]
            GRAF["grafana<br/>Observability Dashboard (:3000 localhost)"]
        end
    end

    Client -->|"HTTPS :443"| NGINX
    Client -->|"REST :8000"| GW
    NGINX -->|"UI + WebSocket"| FE
    NGINX -->|"/api, /auth, /status"| GW
    FE -->|"REST + JWT"| GW

    GW -.->|"Henter JWT signing secret"| VAULT
    GW -->|"/auth/*"| ID
    GW -->|"Load Balanced"| MS1
    GW -->|"Load Balanced"| MS2
    GW -->|"/activities/*"| AS
    GW -->|"/api/followups/*"| FS
    GW -->|"/api/trainingplans/*"| TP

    MS1 --> MDB
    MS2 --> MDB
    TP --> TPDB

    AS -.->|"AMQP: MedlemBlevInaktiv"| MQ
    MQ -.->|"Subscribe"| FS
    FS -->|"Service-JWT"| MS1

    PROM -->|"Pusher container-logs"| LOKI
    GRAF -->|"LogQL &amp; X-Correlation-ID"| LOKI
```

---

## Hurtig lokal opstart

**macOS / Linux:**
```bash
chmod +x clone-repos.sh
./clone-repos.sh
docker compose up --build -d
```

**Windows (PowerShell):**
```powershell
powershell -ExecutionPolicy Bypass -File .\clone-repos.ps1
docker compose up --build -d
```

### Lokale adgangspunkter
| Tjeneste | Lokal URL | Beskrivelse |
| :--- | :--- | :--- |
| **Nginx HTTPS (Frontend + API)** | `https://localhost:8443` | Samlet TLS 1.3 HTTPS-indgang for både Blazor UI og API |
| **Blazor Frontend** | `http://localhost:5100` | Medlemsapp, Trænerportal & Split-Screen demo |
| **YARP API-Gateway & Status** | `http://localhost:8000/status` | Viser `Healthy`-status, `vaultSecretsActive` og svartider på alle 10 komponenter |
| **Grafana Dashboard (Loki)** | `http://localhost:3000` | Login `admin` / `admin` → *FitLife Digital — Centraliseret Logging & Korrelations-ID* |
| **HashiCorp Vault UI** | `http://localhost:8200` | Token: `fitlife-vault-root-token` (`secret/fitlife`) |
| **RabbitMQ Management** | `http://localhost:15672` | Login `guest` / `guest` → køen `medlem-blev-inaktiv` |

### Skalering af `member-service` til endnu flere instanser
Fordi interne microservices bruger `expose: ["8080"]` frem for direkte host-portbinding, kan `member-service` skaleres frit op/ned uden nedetid:
```bash
docker compose up -d --scale member-service=3
```
Respons-headeren `X-Served-By` viser live, hvilken container-instans der betjente kaldet.

---

## Deploy til Azure (med Azure Bicep IaC + Container Registry + HTTPS)

### Trin 1: Provisionér Azure-infrastruktur med Bicep

**Fra Windows (PowerShell):**
```powershell
winget install -e --id Microsoft.AzureCLI
az login
cd azure
powershell -ExecutionPolicy Bypass -File .\deploy-bicep.ps1
```

**Fra macOS / Linux:**
```bash
cd azure
chmod +x deploy-bicep.sh
./deploy-bicep.sh
```
Scriptet validerer og deployer [main.bicep](azure/main.bicep), som automatisk opretter Resource Group, VNet, Network Security Group (kun port `22`, `80`, `443` og `8000`), Statisk IP med DNS-navn (`<label>.norwayeast.cloudapp.azure.com`) og Ubuntu 24.04 LTS VM (`Standard_B2s_v2`) med Docker forudinstalleret via `cloud-init`.

### Trin 2: Start FitLife Digital + Let's Encrypt HTTPS på Azure-VM'en
Log ind via `sshCommand`-outputtet fra Bicep og kør:
```bash
git clone https://github.com/FitlifeDigital/Infrastructure.git
cd Infrastructure
bash deploy-azure.sh --domain <DIT-FQDN>.norwayeast.cloudapp.azure.com --email <DIN-EMAIL>
```
Scriptet:
1. Genererer kryptografisk stærke produktionshemmeligheder i `.env` (`chmod 600`) og indlæser dem i **HashiCorp Vault**.
2. Trækker de semantisk versionerede container-images fra GitHub Container Registry (`docker-compose.prod.yml`) uden kildekode på serveren *(med automatisk fallback hvis pakkerne på GitHub endnu står som private)*.
3. Udsteder et betroet **Let's Encrypt TLS-certifikat** til jeres Azure-domæne og aktiverer HTTPS på port `443`.

### Trin 3: Tilgå Grafana, Vault & RabbitMQ sikkert på Azure via SSH-tunnel
Da interne driftsværktøjer følger *princippet om mindste privilegium* og kun lytter på `127.0.0.1` på VM'en, tilgås de sikkert gennem en krypteret SSH-tunnel fra din Mac:
```bash
ssh -L 3000:127.0.0.1:3000 -L 8200:127.0.0.1:8200 -L 15672:127.0.0.1:15672 azureuser@<DIT-FQDN>
```
Åbn derefter `http://localhost:3000` (Grafana), `http://localhost:8200` (Vault) og `http://localhost:15672` (RabbitMQ) lokalt.
