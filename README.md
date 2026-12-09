# FitLife Digital — Fælles Infrastruktur, Docker Compose & API-Gateway

Samlet orkestrering af hele **FitLife Digital PoC** med **Docker Compose**, **YARP API-Gateway** (C# / .NET 9), **RabbitMQ**, **PostgreSQL 17** og **platform-monitorering**.

## Hurtig opstart for hele gruppen

Sørg for at alle repos ligger som nabomapper i samme overmappe (scriptet kloner automatisk dem, du mangler):

```bash
chmod +x clone-repos.sh
./clone-repos.sh
docker compose up --build -d
```

## Komponenter og porte

| Container | Teknologi | Host-URL | Intern Docker-adresse | Formål |
| :--- | :--- | :--- | :--- | :--- |
| **`frontend`** | Blazor Web App (.NET 9) | `http://localhost:5100` | `http://frontend:8080` | Medlemsapp (mobil), Trænerportal (web) & Split-Screen demo |
| **`api-gateway`** | YARP Reverse Proxy (.NET 9) | `http://localhost:8000` | `http://api-gateway:8080` | Samlet indgangspunkt, rate-limiting & `/status`-monitorering |
| **`identity-service`** | ASP.NET Core (.NET 9) | `http://localhost:5058` | `http://identity-service:8080` | Login (`POST /auth/login`) og udstedelse af HS256 JWT |
| **`member-service`** | ASP.NET Core + EF Core | `http://localhost:5057` | `http://member-service:8080` | Medlem, trænerrelation, GDPR-samtykke & 2012-adapter |
| **`member-db`** | PostgreSQL 17 | `localhost:5433` | `member-db:5432` | Dedikeret database for `MemberService` (database-per-service) |
| **`trainingplan-service`** | ASP.NET Core + EF Core | `http://localhost:5065` | `http://trainingplan-service:8080` | Træningsplaner, pause- og genstartsflow |
| **`trainingplan-db`** | PostgreSQL 17 | `localhost:5434` | `trainingplan-db:5432` | Dedikeret database for `TrainingPlanService` (database-per-service) |
| **`activity-service`** | ASP.NET Core (.NET 9) | `http://localhost:5222` | `http://activity-service:8080` | Aktivitetsregistrering og 14-dages inaktivitetspolitik |
| **`followup-service`** | ASP.NET Core (.NET 9) | `http://localhost:5039` | `http://followup-service:8080` | Opfølgningssager (*"Trænger til et skub"*) og personlige skub |
| **`rabbitmq`** | RabbitMQ 3 Management | `http://localhost:15672` | `rabbitmq:5672` | Asynkron message broker (`guest` / `guest` i web-UI) |

## Overvågning (Observability) og Resiliens

- **Samlet platform-status (JSON):** `GET http://localhost:8000/status` – tjekker helbred og svartid i millisekunder på alle kørende services, PostgreSQL og RabbitMQ.
- **Container healthchecks:** `member-db`, `rabbitmq`, `member-service`, `api-gateway` og `frontend` overvåges løbende af Docker (`docker compose ps`).
- **Rate Limiting & Auto-restart:** `api-gateway` beskytter bagvedliggende services med fixed-window rate limiting (`429 Too Many Requests`), og alle containere kører med `restart: unless-stopped`.

## Deployment-diagram (til Afsnit 4 i rapporten)

```mermaid
flowchart TB
    Browser["Brugerens Browser<br/>(Medlem / Træner)"]

    subgraph Docker["Docker Host · Bridge Network (fitlife-net)"]
        FE["frontend<br/>Blazor Web App (:5100 -> :8080)"]
        GW["api-gateway<br/>YARP + Rate Limiter + /status (:8000 -> :8080)"]

        ID["identity-service<br/>JWT Udstedelse (:5058 -> :8080)"]
        MS["member-service<br/>Medlemskab &amp; 2012-Adapter (:5057 -> :8080)"]
        TP["trainingplan-service<br/>Træningsplan &amp; Pause (:5065 -> :8080)"]
        AS["activity-service<br/>Aktivitet &amp; 14-dages regel (:5222 -> :8080)"]
        FS["followup-service<br/>Opfølgning &amp; Skub (:5039 -> :8080)"]

        MDB[("member-db<br/>PostgreSQL 17 (:5433 -> :5432)")]
        TPDB[("trainingplan-db<br/>PostgreSQL 17 (:5434 -> :5432)")]
        MQ[["rabbitmq<br/>Message Broker (:5672 / UI :15672)"]]
    end

    Browser -->|"HTTP :5100"| FE
    Browser -->|"REST / Postman :8000"| GW
    FE -->|"Alle API-kald via Gateway"| GW

    GW -->|"/auth/*"| ID
    GW -->|"/api/members/* &amp; /api/trainers/*"| MS
    GW -->|"/api/trainingplans/*"| TP
    GW -->|"/activities/* &amp; /members/*/status"| AS
    GW -->|"/api/followups/*"| FS

    MS -->|"EF Core / TCP"| MDB
    TP -->|"EF Core / TCP"| TPDB
    AS -.->|"Event: MedlemBlevInaktiv (AMQP)"| MQ
    MQ -.->|"Subscribe (AMQP)"| FS
    FS -->|"GET /api/members/{id}"| MS
```

## Ruter gennem API-Gatewayen (`http://localhost:8000`)

- `GET  http://localhost:8000/health` → Gateway health check
- `GET  http://localhost:8000/status` → Samlet overvågning af hele platformen
- `POST http://localhost:8000/auth/login` → `identity-service`
- `GET  http://localhost:8000/api/members/{id}` → `member-service`
- `PUT  http://localhost:8000/api/members/{id}/consent` → `member-service`
- `GET  http://localhost:8000/api/trainers/{trainerId}/members` → `member-service`
- `POST http://localhost:8000/activities` → `activity-service`
- `GET  http://localhost:8000/members/{id}/status` → `activity-service`
- `POST http://localhost:8000/api/followups/inactive` → `followup-service`
- `GET  http://localhost:8000/api/followups/trainer/{trainerId}` → `followup-service`
- `POST http://localhost:8000/api/trainingplans` → `trainingplan-service`
- `POST http://localhost:8000/api/trainingplans/{id}/pause` → `trainingplan-service`
- `POST http://localhost:8000/api/trainingplans/{id}/resume` → `trainingplan-service`

---

## Deploy til Azure (Azure for Students)

Hele platformen (alle 10 containere) kan køres på én **Azure Linux Virtual Machine** med følgende anbefalede opsætning:

### 1. Opret VM i Azure Portal
- **Image:** `Ubuntu Server 24.04 LTS (x64)`
- **Size:** `Standard_B2s` eller `Standard_B2ats_v2` (2 vCPU, 4 GB RAM – dækkes af Azure for Students)
- **Inbound Port Rules (Network Security Group):**
  - `22 (SSH)`
  - `80 (HTTP)` – til Blazor-frontenden (`FRONTEND_PORT=80`)
  - `8000 (TCP)` – til YARP API-Gatewayen og `/status`
  - *(Alle databaser, RabbitMQ og interne microservices er bundet til `127.0.0.1` i `docker-compose.yml` og er dermed aldrig eksponeret direkte mod internettet).*
- **DNS-navn (valgfrit, giver et pænt link til rapportens forside):** Gå ind på VM'ens *Public IP address* → *Configuration* → sæt **DNS name label** til fx `fitlife-digital` (giver `http://fitlife-digital.northeurope.cloudapp.azure.com`).

### 2. Kør 1-kommando deploy via SSH på Azure-VM'en

```bash
ssh azureuser@<DIN-AZURE-IP>

git clone -b develop https://github.com/FitlifeDigital/Infrastructure.git
cd Infrastructure
bash deploy-azure.sh
```

Scriptet installerer automatisk Docker, kloner alle nabo-repos på `develop`, genererer stærke tilfældige hemmeligheder til `JWT_KEY` og `POSTGRES_PASSWORD` i `.env`, og starter alle 10 containere.

### 3. Opdatering på Azure når gruppen merger ny kode til `develop`

```bash
cd ~/Infrastructure && bash deploy-azure.sh
```
