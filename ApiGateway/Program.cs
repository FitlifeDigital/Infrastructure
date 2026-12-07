using System.Diagnostics;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.RateLimiting;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddHealthChecks();
builder.Services.AddHttpClient("MonitorClient", client =>
{
    client.Timeout = TimeSpan.FromSeconds(2.5);
});

// Resiliens: Rate limiting på API-Gatewayen (beskytter downstream microservices)
builder.Services.AddRateLimiter(options =>
{
    options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(context =>
        RateLimitPartition.GetFixedWindowLimiter(
            partitionKey: context.Connection.RemoteIpAddress?.ToString() ?? "global",
            factory: _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = 200,
                Window = TimeSpan.FromMinutes(1),
                QueueLimit = 0
            }));
});

builder.Services.AddReverseProxy()
    .LoadFromConfig(builder.Configuration.GetSection("ReverseProxy"));

var app = builder.Build();

// Observability: Struktureret request-logging med svartid i ms gennem gatewayen
app.Use(async (context, next) =>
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
});

app.UseRateLimiter();

app.MapHealthChecks("/health");

// Samlet overvågning af kritiske komponenter på tværs af platformen
app.MapGet("/status", async (IHttpClientFactory httpFactory, IConfiguration config) =>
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

            // IdentityService har intet /health endpoint, men svarer 400 på tom login når den er oppe
            var isUp = resp.IsSuccessStatusCode || (int)resp.StatusCode == 400;
            return new ComponentHealthResult(
                Component: kvp.Key,
                Healthy: isUp,
                HttpStatus: (int)resp.StatusCode,
                LatencyMs: sw.ElapsedMilliseconds);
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
        platform = "FitLife Digital PoC",
        checkedAtUtc = DateTime.UtcNow,
        overallStatus = allHealthy ? "Healthy" : "Degraded",
        components = checks
    });
});

app.MapReverseProxy();

app.Run();

public record ComponentHealthResult(
    string Component,
    bool Healthy,
    int HttpStatus,
    long LatencyMs,
    string? Error = null);
