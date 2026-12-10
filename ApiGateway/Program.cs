using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.IdentityModel.Tokens;

var builder = WebApplication.CreateBuilder(args);

// --- Observability: Struktureret JSON-logging til Loki & Grafana (Modul 9) ---
if (!builder.Environment.IsDevelopment())
{
    builder.Logging.ClearProviders();
    builder.Logging.AddJsonConsole(options =>
    {
        options.IncludeScopes = true;
        options.UseUtcTimestamp = true;
        options.TimestampFormat = "yyyy-MM-ddTHH:mm:ss.fffZ";
    });
}

builder.Services.AddHealthChecks();
builder.Services.AddProblemDetails();

builder.Services.AddHttpClient("MonitorClient", client =>
{
    client.Timeout = TimeSpan.FromSeconds(2.5);
});

// --- Sikkerhed: Hent JWT signing key fra HashiCorp Vault (Modul 10) med fallback til miljøkonfiguration ---
var (jwtKey, loadedFromVault) = await VaultSecretLoader.ResolveJwtKeyAsync(builder.Configuration);
var jwtIssuer = builder.Configuration["Jwt:Issuer"] ?? "FitlifeIdentity";
var jwtAudience = builder.Configuration["Jwt:Audience"] ?? "FitlifeDigital";

builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme)
    .AddJwtBearer(options =>
    {
        options.TokenValidationParameters = new TokenValidationParameters
        {
            ValidateIssuer = true,
            ValidIssuer = jwtIssuer,
            ValidateAudience = true,
            ValidAudience = jwtAudience,
            ValidateLifetime = true,
            ValidateIssuerSigningKey = true,
            IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(jwtKey)),
            ClockSkew = TimeSpan.Zero
        };
    });

builder.Services.AddAuthorizationBuilder()
    .AddPolicy("jwt-required", policy => policy.RequireAuthenticatedUser());

// --- Resiliens: Rate limiting på API-Gatewayen (Bulkhead / beskyttelse mod overbelastning, Modul 11) ---
builder.Services.AddRateLimiter(options =>
{
    options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(context =>
        RateLimitPartition.GetFixedWindowLimiter(
            partitionKey: context.Connection.RemoteIpAddress?.ToString() ?? "global",
            factory: _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = 300,
                Window = TimeSpan.FromMinutes(1),
                QueueLimit = 0
            }));
});

// --- Reverse Proxy & Load Balancing (YARP): Aktiv DNS Round-Robin + Instant Failover på skalerede replikaer ---
var roundRobinCounter = 0;
builder.Services.AddReverseProxy()
    .LoadFromConfig(builder.Configuration.GetSection("ReverseProxy"))
    .ConfigureHttpClient((_, handler) =>
    {
        handler.PooledConnectionLifetime = TimeSpan.Zero;
        handler.PooledConnectionIdleTimeout = TimeSpan.Zero;
        handler.ConnectTimeout = TimeSpan.FromSeconds(3);
        handler.ConnectCallback = async (ctx, ct) =>
        {
            var addresses = await Dns.GetHostAddressesAsync(ctx.DnsEndPoint.Host, ct);
            if (addresses.Length == 0)
            {
                throw new SocketException((int)SocketError.HostNotFound);
            }

            var start = (int)( unchecked((uint)Interlocked.Increment(ref roundRobinCounter)) % (uint)addresses.Length );
            Exception? lastError = null;

            for (var i = 0; i < addresses.Length; i++)
            {
                var ip = addresses[(start + i) % addresses.Length];
                var socket = new Socket(ip.AddressFamily, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
                try
                {
                    await socket.ConnectAsync(new IPEndPoint(ip, ctx.DnsEndPoint.Port), ct);
                    return new NetworkStream(socket, ownsSocket: true);
                }
                catch (Exception ex)
                {
                    socket.Dispose();
                    lastError = ex;
                }
            }

            throw lastError ?? new SocketException((int)SocketError.HostUnreachable);
        };
    });

var app = builder.Build();

app.Logger.LogInformation(
    "ApiGateway startet (VaultSecretLoaded={VaultSecretLoaded}, Issuer={Issuer}, Audience={Audience})",
    loadedFromVault,
    jwtIssuer,
    jwtAudience);

app.UseExceptionHandler();

// --- Sikkerhedsheaders & Korrelations-ID + Struktureret Request-Logging (Modul 9 & 10) ---
app.Use(async (context, next) =>
{
    const string correlationHeader = "X-Correlation-ID";
    var incoming = context.Request.Headers[correlationHeader].FirstOrDefault();
    var correlationId = string.IsNullOrWhiteSpace(incoming)
        ? Guid.NewGuid().ToString("N")
        : incoming.Trim();

    context.TraceIdentifier = correlationId;
    context.Request.Headers[correlationHeader] = correlationId;

    context.Response.OnStarting(() =>
    {
        context.Response.Headers[correlationHeader] = correlationId;
        context.Response.Headers["X-Gateway-Instance"] = Environment.MachineName;
        context.Response.Headers["X-Content-Type-Options"] = "nosniff";
        context.Response.Headers["X-Frame-Options"] = "SAMEORIGIN";
        context.Response.Headers["Referrer-Policy"] = "strict-origin-when-cross-origin";
        return Task.CompletedTask;
    });

    using (app.Logger.BeginScope(new Dictionary<string, object>
           {
               ["CorrelationId"] = correlationId,
               ["Service"] = "api-gateway",
               ["Instance"] = Environment.MachineName
           }))
    {
        var sw = Stopwatch.StartNew();
        await next();
        sw.Stop();

        app.Logger.LogInformation(
            "[Gateway] {Method} {Path} -> {StatusCode} ({ElapsedMs} ms)",
            context.Request.Method,
            context.Request.Path,
            context.Response.StatusCode,
            sw.ElapsedMilliseconds);
    }
});

app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();

app.MapHealthChecks("/health").AllowAnonymous();

// --- Semantisk Monitorering af hele platformen (Microservices, DB, RabbitMQ, Vault, Loki & Grafana) ---
app.MapGet("/status", async (HttpContext httpContext, IHttpClientFactory httpFactory, IConfiguration config) =>
{
    var targets = config.GetSection("Monitoring:Targets").Get<Dictionary<string, string>>() ?? new();
    var client = httpFactory.CreateClient("MonitorClient");

    var checks = await Task.WhenAll(targets.Select(async kvp =>
    {
        var sw = Stopwatch.StartNew();
        try
        {
            using var req = kvp.Value.EndsWith("/auth/login", StringComparison.OrdinalIgnoreCase)
                ? new HttpRequestMessage(HttpMethod.Post, kvp.Value)
                {
                    Content = JsonContent.Create(new { username = "", password = "" })
                }
                : new HttpRequestMessage(HttpMethod.Get, kvp.Value);

            using var resp = await client.SendAsync(req);
            sw.Stop();

            var isUp = resp.IsSuccessStatusCode || (int)resp.StatusCode == 400;
            var servedBy = resp.Headers.TryGetValues("X-Served-By", out var values)
                ? values.FirstOrDefault()
                : null;

            return new ComponentHealthResult(
                Component: kvp.Key,
                Healthy: isUp,
                HttpStatus: (int)resp.StatusCode,
                LatencyMs: sw.ElapsedMilliseconds,
                ServedBy: servedBy);
        }
        catch (Exception ex)
        {
            sw.Stop();
            return new ComponentHealthResult(
                Component: kvp.Key,
                Healthy: false,
                HttpStatus: 0,
                LatencyMs: sw.ElapsedMilliseconds,
                Error: ex.Message);
        }
    }));

    var allHealthy = checks.All(c => c.Healthy);
    return Results.Json(new
    {
        platform = "FitLife Digital Cloud Platform",
        version = "1.1.0",
        checkedAtUtc = DateTime.UtcNow,
        correlationId = httpContext.TraceIdentifier,
        vaultSecretsActive = loadedFromVault,
        overallStatus = allHealthy ? "Healthy" : "Degraded",
        components = checks
    });
}).AllowAnonymous();

app.MapReverseProxy();

app.Run();

public record ComponentHealthResult(
    string Component,
    bool Healthy,
    int HttpStatus,
    long LatencyMs,
    string? ServedBy = null,
    string? Error = null);

public static class VaultSecretLoader
{
    public static async Task<(string JwtKey, bool LoadedFromVault)> ResolveJwtKeyAsync(IConfiguration config)
    {
        var fallbackKey = config["Jwt:Key"] ?? "FitlifeDigital-Dev-Secret-Key-2026-Min32Chars!";
        var vaultEnabled = config.GetValue<bool>("Vault:Enabled");
        var vaultAddr = config["Vault:Address"];
        var vaultToken = config["Vault:Token"];
        var secretPath = config["Vault:SecretPath"] ?? "v1/secret/data/fitlife";

        if (!vaultEnabled || string.IsNullOrWhiteSpace(vaultAddr) || string.IsNullOrWhiteSpace(vaultToken))
        {
            return (fallbackKey, false);
        }

        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(2) };
        http.DefaultRequestHeaders.Add("X-Vault-Token", vaultToken);
        var url = $"{vaultAddr.TrimEnd('/')}/{secretPath.TrimStart('/')}";

        for (var attempt = 1; attempt <= 8; attempt++)
        {
            try
            {
                using var resp = await http.GetAsync(url);
                if (resp.IsSuccessStatusCode)
                {
                    await using var stream = await resp.Content.ReadAsStreamAsync();
                    using var doc = await JsonDocument.ParseAsync(stream);
                    if (doc.RootElement.TryGetProperty("data", out var outer) &&
                        outer.TryGetProperty("data", out var inner) &&
                        inner.TryGetProperty("jwt_key", out var keyProp))
                    {
                        var vaultKey = keyProp.GetString();
                        if (!string.IsNullOrWhiteSpace(vaultKey))
                        {
                            return (vaultKey, true);
                        }
                    }
                }
            }
            catch
            {
                // Vault eller vault-init er muligvis stadig ved at starte op
            }

            await Task.Delay(TimeSpan.FromMilliseconds(500));
        }

        return (fallbackKey, false);
    }
}
