use clap::Parser;
use fusion_blossom::mwpm_solver::{PrimalDualSolver, SolverSerial};
use fusion_blossom::util::SyndromePattern;
use micro_blossom::dual_module_qshell::SolverEmbeddedQshellCoyote;
use micro_blossom::resources::MicroBlossomSingle;
use serde_json::json;
use std::path::PathBuf;

#[derive(Debug, Parser)]
struct Args {
    #[arg(long)] graph: PathBuf,
    #[arg(long)] graph_sha256: String,
    #[arg(long)] bridge: PathBuf,
    #[arg(long, default_value_t = false)] nonzero: bool,
}
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args = Args::parse();
    let graph: MicroBlossomSingle = serde_json::from_slice(&std::fs::read(&args.graph)?)?;
    let init = graph.get_initializer();
    let defects = if args.nonzero {
        vec![(0..init.vertex_num).find(|v| !init.virtual_vertices.contains(v)).ok_or("no real graph vertex")?]
    } else { vec![] };
    let syndrome = SyndromePattern::new_vertices(defects.clone());
    let mut solver = SolverEmbeddedQshellCoyote::new(graph, json!({"dual": {
        "bridge_executable": args.bridge,
        "graph_sha256": args.graph_sha256,
        "request_id": 0x4d423031_u32,
        "context_id": 0,
        "initial_round_id": 0,
        "source_endpoint_id": 0x4d420001_u32,
        "route_capability_id": 0x4d420001_u32,
        "expected_decoder_endpoint_id": null,
        "vfpga_id": 0,
        "timeout_ms": 60000
    }}));
    solver.solve_visualizer(&syndrome, None);
    let correction = solver.subgraph_visualizer(None);
    if init.syndrome_of(&correction) != defects.iter().copied().collect() {
        return Err("actual RTL-driven correction has incorrect syndrome".into());
    }
    let mut reference = SolverSerial::new(&init);
    reference.solve_visualizer(&syndrome, None);
    let reference_correction = reference.subgraph_visualizer(None);
    let weight: isize = correction.iter().map(|e| init.weighted_edges[*e].2).sum();
    let reference_weight: isize = reference_correction.iter().map(|e| init.weighted_edges[*e].2).sum();
    if weight != reference_weight { return Err("actual RTL-driven correction weight is not optimal".into()); }
    let driver = &mut solver.dual_module.driver.driver;
    let operations = driver.operations();
    if driver.finish_job()? != operations { return Err("completed operation count mismatch".into()); }
    println!("MICRO_PRIMAL_RTL_ORACLE_PASS {}", json!({
        "graph_sha256": args.graph_sha256,
        "defects": defects,
        "correction_edges": correction,
        "weight": weight,
        "reference_weight": reference_weight,
        "operations": operations,
        "measurement": "FPGA-side service cycles across complete primal-driven workload; CPU and PCIe excluded"
    }));
    Ok(())
}
