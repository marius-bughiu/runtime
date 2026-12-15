// Licensed to the .NET Foundation under one or more agreements.
// The .NET Foundation licenses this file to you under the MIT license.

using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Authentication;
using System.Security.Authentication.ExtendedProtection;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading.Tasks;
using Xunit;

namespace System.Net.Security.Tests
{
    using Configuration = System.Net.Test.Common.Configuration;

    public class TransportContextTest
    {
        [Fact]
        [PlatformSpecific(TestPlatforms.Linux | TestPlatforms.OSX)]
        public async Task EndpointBinding_UsesRsaPssSignatureHash()
        {
            using RSA rsa = RSA.Create(2048);
            foreach (HashAlgorithmName hash in new[] { HashAlgorithmName.SHA256, HashAlgorithmName.SHA384, HashAlgorithmName.SHA512 })
            {
                var request = new CertificateRequest("CN=localhost", rsa, hash, RSASignaturePadding.Pss);
                var names = new SubjectAlternativeNameBuilder();
                names.AddDnsName("localhost");
                request.CertificateExtensions.Add(names.Build());
                using X509Certificate2 certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
                Assert.Equal("1.2.840.113549.1.1.10", certificate.SignatureAlgorithm.Value);

                (Stream clientStream, Stream serverStream) = TestHelper.GetConnectedStreams();
                using (clientStream)
                using (serverStream)
                using (var client = new SslStream(clientStream, false, (_, cert, _, _) => certificate.Equals(cert)))
                using (var server = new SslStream(serverStream))
                {
                    await TestConfiguration.WhenAllOrAnyFailedWithTimeout(
                        client.AuthenticateAsClientAsync("localhost"),
                        server.AuthenticateAsServerAsync(certificate));

                    byte[] binding = ReadEndpointBinding(server);
                    Assert.Equal(binding, ReadEndpointBinding(client));
                    Assert.True(binding.AsSpan().EndsWith(certificate.GetCertHash(hash)), hash.Name);
                }
            }
        }

        [Fact]
        public void EndpointBinding_RecognizesAnonymousCipherSuites()
        {
            // Validate the negotiated-suite guard independently of platform TLS policy.
            MethodInfo classify = typeof(SslStream).GetMethod("IsAnonymousCipherSuite", BindingFlags.Static | BindingFlags.NonPublic);
            Assert.NotNull(classify);
            foreach (TlsCipherSuite suite in Enum.GetValues<TlsCipherSuite>())
            {
                bool anonymous = suite.ToString().Contains("_anon_", StringComparison.Ordinal);
                Assert.Equal(anonymous, (bool)classify.Invoke(null, new object[] { suite }));
            }
        }

        [Fact]
        [ActiveIssue("https://github.com/dotnet/runtime/issues/68206", TestPlatforms.Android)]
        public async Task TransportContext_ConnectToServerWithSsl_GetExpectedChannelBindings()
        {
            (Stream clientStream, Stream serverStream) = TestHelper.GetConnectedStreams();
            using (clientStream)
            using (serverStream)
            {
                using (var client = new SslStream(clientStream, false, TestHelper.AllowAnyServerCertificate, null, EncryptionPolicy.RequireEncryption))
                using (var server = new SslStream(serverStream))
                {
                    await TestConfiguration.WhenAllOrAnyFailedWithTimeout(
                        client.AuthenticateAsClientAsync("localhost", null, SslProtocols.None, false),
                        server.AuthenticateAsServerAsync(TestConfiguration.ServerCertificate));

                    TransportContext context = client.TransportContext;
                    CheckTransportContext(context);
                }
            }
        }

        [Fact]
        [PlatformSpecific(TestPlatforms.Linux | TestPlatforms.OSX | TestPlatforms.Windows)]
        public async Task EndpointBinding_MatchesOnBothEndsOfServerAuthenticatedStream()
        {
            (Stream clientStream, Stream serverStream) = TestHelper.GetConnectedStreams();
            using (clientStream)
            using (serverStream)
            using (var client = new SslStream(clientStream, false, (_, cert, _, _) => TestConfiguration.ServerCertificate.Equals(cert)))
            using (var server = new SslStream(serverStream))
            {
                await TestConfiguration.WhenAllOrAnyFailedWithTimeout(
                    client.AuthenticateAsClientAsync("localhost"),
                    server.AuthenticateAsServerAsync(TestConfiguration.ServerCertificate));

                Assert.Equal(ReadEndpointBinding(client), ReadEndpointBinding(server));
            }
        }

        [Fact]
        [PlatformSpecific(TestPlatforms.Linux | TestPlatforms.OSX | TestPlatforms.Windows)]
        public async Task EndpointBinding_RequiresAuthenticatedStream()
        {
            using X509Certificate2 clientCertificate = Configuration.Certificates.GetClientCertificate();
            bool checkedDuringValidation = false;
            bool ValidateClient(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors)
            {
                var stream = Assert.IsType<SslStream>(sender);
                Assert.False(stream.IsAuthenticated);
                AssertUnavailable(stream.TransportContext);
                checkedDuringValidation = true;
                return clientCertificate.Equals(certificate);
            }

            static void AssertUnavailable(TransportContext context)
            {
                using ChannelBinding binding = context.GetChannelBinding(ChannelBindingKind.Endpoint);
                Assert.Null(binding);
            }

            TransportContext clientContext, serverContext;
            (Stream clientStream, Stream serverStream) = TestHelper.GetConnectedStreams();
            using (clientStream)
            using (serverStream)
            using (var client = new SslStream(clientStream, false, (_, cert, _, _) => TestConfiguration.ServerCertificate.Equals(cert)))
            using (var server = new SslStream(serverStream, false, ValidateClient))
            {
                clientContext = client.TransportContext;
                serverContext = server.TransportContext;
                AssertUnavailable(clientContext);
                AssertUnavailable(serverContext);

                await TestConfiguration.WhenAllOrAnyFailedWithTimeout(
                    client.AuthenticateAsClientAsync("localhost", new X509CertificateCollection { clientCertificate }, SslProtocols.None, false),
                    server.AuthenticateAsServerAsync(TestConfiguration.ServerCertificate, true, SslProtocols.None, false));

                Assert.True(checkedDuringValidation);
                Assert.Equal(ReadEndpointBinding(client), ReadEndpointBinding(server));
            }

            AssertUnavailable(clientContext);
            AssertUnavailable(serverContext);
        }

        [Fact]
        [PlatformSpecific(TestPlatforms.Linux | TestPlatforms.OSX | TestPlatforms.Windows)]
        public async Task EndpointBinding_OmitsBindingForAnonymousSuiteMetadata()
        {
            (Stream clientStream, Stream serverStream) = TestHelper.GetConnectedStreams();
            using (clientStream)
            using (serverStream)
            using (var client = new SslStream(clientStream, false, (_, cert, _, _) => TestConfiguration.ServerCertificate.Equals(cert)))
            using (var server = new SslStream(serverStream))
            {
                await TestConfiguration.WhenAllOrAnyFailedWithTimeout(
                    client.AuthenticateAsClientAsync("localhost"),
                    server.AuthenticateAsServerAsync(TestConfiguration.ServerCertificate));

                // Keep the platform's TLS policy intact. Only substitute the managed suite
                // metadata during a synchronous binding query on each idle test stream.
                FieldInfo info = typeof(SslStream).GetField("_connectionInfo", BindingFlags.Instance | BindingFlags.NonPublic);
                Assert.NotNull(info);
                PropertyInfo suite = info.FieldType.GetProperty(nameof(TlsCipherSuite));
                Assert.NotNull(suite);
                foreach (SslStream stream in new[] { client, server })
                {
                    byte[] expected = ReadEndpointBinding(stream);
                    object original = info.GetValue(stream);
                    object simulated = info.GetValue(stream);
                    suite.SetValue(simulated, TlsCipherSuite.TLS_DH_anon_WITH_AES_128_GCM_SHA256);
                    try
                    {
                        info.SetValue(stream, simulated);
                        Assert.Equal(TlsCipherSuite.TLS_DH_anon_WITH_AES_128_GCM_SHA256, stream.NegotiatedCipherSuite);
                        using ChannelBinding binding = stream.TransportContext.GetChannelBinding(ChannelBindingKind.Endpoint);
                        Assert.Null(binding);
                    }
                    finally
                    {
                        info.SetValue(stream, original);
                    }

                    Assert.Equal(expected, ReadEndpointBinding(stream));
                }
            }
        }

        [Fact]
        [PlatformSpecific(TestPlatforms.Linux | TestPlatforms.OSX | TestPlatforms.Windows)]
        public async Task EndpointBinding_MutualTlsUsesServerCertificateAfterCallerDisposal()
        {
            using X509Certificate2 serverCertificate = Configuration.Certificates.GetServerCertificate();
            using X509Certificate2 clientCertificate = Configuration.Certificates.GetClientCertificate();
            Assert.NotEqual(serverCertificate.Thumbprint, clientCertificate.Thumbprint);
            Assert.Equal("1.2.840.113549.1.1.11", serverCertificate.SignatureAlgorithm.Value); // sha256WithRSAEncryption
            byte[] expected = serverCertificate.GetCertHash(HashAlgorithmName.SHA256);

            (Stream clientStream, Stream serverStream) = TestHelper.GetConnectedStreams();
            using (clientStream)
            using (serverStream)
            using (var client = new SslStream(clientStream, false, (_, cert, _, _) => serverCertificate.Equals(cert)))
            using (var server = new SslStream(serverStream, false, (_, cert, _, _) => clientCertificate.Equals(cert)))
            {
                await TestConfiguration.WhenAllOrAnyFailedWithTimeout(
                    client.AuthenticateAsClientAsync("localhost", new X509CertificateCollection { clientCertificate }, SslProtocols.None, false),
                    server.AuthenticateAsServerAsync(serverCertificate, true, SslProtocols.None, false));
                Assert.True(client.IsMutuallyAuthenticated);
                Assert.True(server.IsMutuallyAuthenticated);

                serverCertificate.Dispose();
                byte[] clientBinding = ReadEndpointBinding(client);
                byte[] serverBinding = ReadEndpointBinding(server);
                Assert.Equal(clientBinding, serverBinding);
                Assert.True(serverBinding.AsSpan().EndsWith(expected));
            }
        }

        private static byte[] ReadEndpointBinding(SslStream stream)
        {
            using ChannelBinding binding = stream.TransportContext.GetChannelBinding(ChannelBindingKind.Endpoint);
            Assert.NotNull(binding);
            Assert.False(binding.IsInvalid);
            Assert.True(binding.Size > 0);
            var data = new byte[binding.Size];
            Marshal.Copy(binding.DangerousGetHandle(), data, 0, data.Length);
            return data;
        }

        private static void CheckTransportContext(TransportContext context)
        {
            using ChannelBinding cbt1 = context.GetChannelBinding(ChannelBindingKind.Endpoint);
            using ChannelBinding cbt2 = context.GetChannelBinding(ChannelBindingKind.Unique);
            using ChannelBinding cbt3 = context.GetChannelBinding(ChannelBindingKind.Unknown);

            CheckChannelBinding(ChannelBindingKind.Endpoint, cbt1);
            CheckChannelBinding(ChannelBindingKind.Unique, cbt2);
            CheckChannelBinding(ChannelBindingKind.Unknown, cbt3);

            Assert.True(cbt1 != null, "ChannelBindingKind.Endpoint token data should be returned.");

            if (OperatingSystem.IsMacOS())
            {
                Assert.True(cbt2 == null, "ChannelBindingKind.Unique token data is not expected on OSX platform.");
            }
            else
            {
                Assert.True(cbt2 != null, "ChannelBindingKind.Unique token data should be returned.");
            }

            Assert.True(cbt3 == null, "ChannelBindingKind.Unknown token data should not be returned.");
        }

        private static void CheckChannelBinding(ChannelBindingKind kind, ChannelBinding channelBinding)
        {
            if (channelBinding != null)
            {
                const string PrefixEndpoint = "tls-server-end-point:";
                const string PrefixUnique = "tls-unique:";

                Assert.True(!channelBinding.IsInvalid, "Channel binding token should be marked as a valid SafeHandle.");
                Assert.True(channelBinding.Size > 0, "Number of bytes in a valid channel binding token should be greater than zero.");
                var bytes = new byte[channelBinding.Size];
                Marshal.Copy(channelBinding.DangerousGetHandle(), bytes, 0, channelBinding.Size);
                Assert.Equal(channelBinding.Size, bytes.Length);

                string cbt = Encoding.ASCII.GetString(bytes);
                string expectedPrefix = (kind == ChannelBindingKind.Endpoint) ? PrefixEndpoint : PrefixUnique;
                Assert.Contains(expectedPrefix, cbt);
            }
        }
    }
}
