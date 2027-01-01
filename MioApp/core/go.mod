module miocore

go 1.27.5

require github.com/orgmio/mio/v2 v2.4.4

require (
	github.com/andybalholm/brotli v1.3.0 // indirect
	github.com/apernet/quic-go v0.67.0 // indirect
	github.com/klauspost/compress v1.21.0 // indirect
	github.com/quic-go/qpack v0.6.0 // indirect
	github.com/refraction-networking/utls v1.8.2 // indirect
	github.com/things-go/go-socks5 v0.1.4 // indirect
	golang.org/x/crypto v0.62.0 // indirect
	golang.org/x/net v0.65.0 // indirect
	golang.org/x/sys v0.51.0 // indirect
	golang.org/x/text v0.45.0 // indirect
)

replace (
	github.com/apernet/quic-go => github.com/HyNetworks/quic-go v0.67.1-0.20261224231705-6f76cf5b5d74
	github.com/orgmio/mio/v2 => ./mio-src
)
