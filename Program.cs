using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

try
{
    var config = ConfigLoader.Load("config.yaml");
    var httpServer = new WebServer(
        config.Port,
        config.ContentPath,
        redirectToHttps: config.Https.Enabled,
        httpsPort: config.Https.Port
    );

    if (!config.Https.Enabled)
    {
        await httpServer.RunAsync();
        return;
    }

    var cert = LoadCertificateContext(config);
    var httpsServer = new HttpsWebServer(config.Https.Port, config.ContentPath, cert);

    await Task.WhenAll(
        httpServer.RunAsync(),
        httpsServer.RunAsync()
    );
}
catch (InvalidOperationException ex)
{
    Console.Error.WriteLine(ex.Message);
    Environment.ExitCode = 1;
}

static SslStreamCertificateContext LoadCertificateContext(ServerConfig config)
{
    var pem = config.Https.Certificate.Pem;
    X509Certificate2 certificate;
    var certificates = new X509Certificate2Collection();

    if (pem.UsePem)
    {
        certificate = string.IsNullOrWhiteSpace(pem.KeyPassword)
            ? X509Certificate2.CreateFromPemFile(pem.CertPath, pem.KeyPath)
            : X509Certificate2.CreateFromEncryptedPemFile(
                pem.CertPath,
                pem.KeyPassword,
                pem.KeyPath
            );

        // The first certificate is the leaf; any subsequent PEM certificates
        // (for example in a fullchain.pem) can supply the issuing chain.
        certificates.ImportFromPemFile(pem.CertPath);
        if (!string.IsNullOrWhiteSpace(pem.ChainPath))
        {
            if (!File.Exists(pem.ChainPath))
            {
                throw new InvalidOperationException($"HTTPS chain file not found: '{pem.ChainPath}'.");
            }

            var chain = new X509Certificate2Collection();
            chain.ImportFromPemFile(pem.ChainPath);
            if (chain.Count == 0)
            {
                throw new InvalidOperationException($"HTTPS chain file contains no certificates: '{pem.ChainPath}'.");
            }
            certificates.AddRange(chain);
        }
    }
    else
    {
        certificates = X509CertificateLoader.LoadPkcs12CollectionFromFile(
            config.Https.Certificate.Path,
            config.Https.Certificate.Password
        );
        certificate = certificates.Cast<X509Certificate2>().FirstOrDefault(c => c.HasPrivateKey)
            ?? throw new InvalidOperationException("HTTPS PFX certificate does not contain a private key.");
    }

    // Keep only distinct supplementary certificates, excluding the leaf.
    var intermediates = new X509Certificate2Collection();
    var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { certificate.Thumbprint };
    foreach (var candidate in certificates)
    {
        if (seen.Add(candidate.Thumbprint))
        {
            intermediates.Add(candidate);
        }
    }

    // Build once at startup and reuse across TLS handshakes.
    // The system trust store remains unchanged; this is not a custom trust policy.
    return SslStreamCertificateContext.Create(certificate, intermediates);
}
