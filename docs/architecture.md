# Architecture

The paper organizes QShell around a host management path and a resident per-round decoder path. The diagram follows a decoder request from admission through FPGA execution and correction return, with telemetry feeding measurements back to the host.

```mermaid
flowchart TB
    request[Decoder request]

    subgraph host[Host control plane]
        catalog[Decoder catalog]
        services[Service table]
        admission[Placement and timing admission]
        driver[QShell driver]

        catalog --> admission
        services --> admission
        admission --> driver
    end

    subgraph fpga[Decoder FPGA]
        subgraph resident[Resident QShell region]
            ingress[Peer ingress]
            routes[Route dispatcher]
            scheduler[Record scheduler]
            validation[Correction validation]
            frame[Pauli frame]
            telemetry[Timing and health counters]
        end

        subgraph slots[Decoder service slots]
            primary[Primary decoder service]
            fallback[Fallback decoder service]
        end
    end

    producer[Syndrome producer] --> ingress
    ingress --> routes
    routes --> scheduler
    scheduler --> primary
    scheduler --> fallback
    primary --> validation
    fallback --> validation
    validation --> frame
    frame --> controller[Controller endpoint]

    request --> admission
    driver -. routes and queue limits .-> routes
    driver -. service loading .-> slots
    telemetry -. measurements .-> services

    classDef data fill:#fce8e6,stroke:#a33,stroke-width:1px;
    classDef control fill:#e7f0ff,stroke:#3567a8,stroke-width:1px;
    classDef service fill:#fff4cc,stroke:#8a6d1d,stroke-width:1px;

    class ingress,routes,scheduler,validation,frame data;
    class request,catalog,services,admission,driver,telemetry control;
    class primary,fallback service;
```

A route capability identifies the producer, decode context, decoder service, and correction endpoint, while recording the schemas and bounds used for admission. Route changes commit at round boundaries, and correction validation checks the context, round, service generation, and route version against retained ownership.
