`micro_top.sv` and `micro_bridge.cpp` are the Fig. 7 MicroBlossom latency bench of the ASPLOS'27
artifact (`artifact/latency/microblossom` on the `artifact-evaluation` branch), unchanged. The
bench instantiates the native MBQ1 core and the QShell application on the same accelerator,
drives both with the same command stream and counts 4 ns cycles from the first BeginJob
handshake to the final EndJob response. `../qshell_lane.py build` compiles it against the
accelerator generated for a decoding graph.
