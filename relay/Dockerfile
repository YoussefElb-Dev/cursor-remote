FROM golang:1.24-alpine AS builder
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY protocol ./protocol
COPY relay ./relay
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/pocketide-relay ./relay/cmd/pocketide-relay

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=builder /out/pocketide-relay /pocketide-relay
EXPOSE 8443
ENV POCKETIDE_RELAY_ADDR=:8443
ENTRYPOINT ["/pocketide-relay"]
