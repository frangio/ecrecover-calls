//! Runs the stock reth CLI with an EVM config that logs every call to the ecrecover precompile.
//!
//! Use it like `reth`, for example `ecrecover-collector re-execute --datadir ... --from N --to M`.
//! Rows go to the directory in `ECRECOVER_OUT` (default `.`).

mod inspector;
mod sink;

use inspector::Collector;
use reth_chainspec::ChainSpec;
use reth_ethereum_cli::{chainspec::EthereumChainSpecParser, Cli};
use reth_ethereum_consensus::EthBeaconConsensus;
use reth_ethereum_primitives::EthPrimitives;
use reth_evm_ethereum::{EvmFactory, RethEvmFactory};
use reth_node_builder::{
    components::{BasicPayloadServiceBuilder, ComponentsBuilder, ExecutorBuilder},
    node::{FullNodeTypes, NodeTypes},
    BuilderContext, Node, NodeAdapter,
};
use reth_node_ethereum::{
    EthEngineTypes, EthEvmConfig, EthereumAddOns, EthereumConsensusBuilder,
    EthereumEngineValidatorBuilder, EthereumEthApiBuilder, EthereumNetworkBuilder, EthereumNode,
    EthereumPayloadBuilder, EthereumPoolBuilder,
};
use reth_provider::EthStorage;
use std::sync::Arc;

/// The standard Ethereum EVM factory, plus a [`Collector`] inspector on every EVM it builds.
#[derive(Debug, Clone, Default)]
pub struct CollectorFactory(RethEvmFactory);

impl EvmFactory for CollectorFactory {
    type Types = evm2::BaseEvmTypes;
    type SpecId = evm2::SpecId;

    fn spec_id(&self, spec: evm2::SpecId) -> evm2::SpecId {
        EvmFactory::spec_id(&self.0, spec)
    }

    fn tx_registry(
        &self,
        spec: evm2::SpecId,
    ) -> evm2::registry::TxRegistry<Self::Types, evm2::TxResult<Self::Types>> {
        EvmFactory::tx_registry(&self.0, spec)
    }

    fn precompiles(&self, spec: evm2::SpecId) -> evm2::Precompiles<Self::Types> {
        EvmFactory::precompiles(&self.0, spec)
    }

    fn configure_evm(&self, evm: &mut evm2::Evm<'_, Self::Types>) {
        EvmFactory::configure_evm(&self.0, evm);
        // Also called when an EVM is reconfigured mid-block; keep the inspector and its count.
        if evm.inspector().is_none() {
            evm.set_inspector(Collector::default());
        }
    }
}

type CollectorEvmConfig = EthEvmConfig<ChainSpec, CollectorFactory>;

fn collector_evm_config(spec: Arc<ChainSpec>) -> CollectorEvmConfig {
    EthEvmConfig::new_with_evm_factory(spec, CollectorFactory::default())
}

/// Builds the collector EVM config for the node components.
#[derive(Debug, Default, Clone, Copy)]
pub struct CollectorExecutorBuilder;

impl<N> ExecutorBuilder<N> for CollectorExecutorBuilder
where
    N: FullNodeTypes<Types: NodeTypes<ChainSpec = ChainSpec, Primitives = EthPrimitives>>,
{
    type EVM = CollectorEvmConfig;

    async fn build_evm(self, ctx: &BuilderContext<N>) -> eyre::Result<Self::EVM> {
        Ok(collector_evm_config(ctx.chain_spec()))
    }
}

/// Ethereum node types whose components use the collector EVM config. The CLI takes its EVM
/// config type from the node type, so swapping the config needs its own node type.
#[derive(Debug, Clone, Default)]
pub struct CollectorNode;

impl NodeTypes for CollectorNode {
    type Primitives = EthPrimitives;
    type ChainSpec = ChainSpec;
    type Storage = EthStorage;
    type Payload = EthEngineTypes;
}

impl<N> Node<N> for CollectorNode
where
    N: FullNodeTypes<Types = Self>,
{
    type ComponentsBuilder = ComponentsBuilder<
        N,
        EthereumPoolBuilder,
        BasicPayloadServiceBuilder<EthereumPayloadBuilder>,
        EthereumNetworkBuilder,
        CollectorExecutorBuilder,
        EthereumConsensusBuilder,
    >;

    type AddOns =
        EthereumAddOns<NodeAdapter<N>, EthereumEthApiBuilder, EthereumEngineValidatorBuilder>;

    fn components_builder(&self) -> Self::ComponentsBuilder {
        EthereumNode::components().executor(CollectorExecutorBuilder)
    }

    fn add_ons(&self) -> Self::AddOns {
        EthereumAddOns::default()
    }
}

fn main() -> eyre::Result<()> {
    // run_ranges.sh copies this line into each range's DONE file.
    eprintln!("ecrecover-collector commit={}", env!("COLLECTOR_COMMIT"));
    let out_dir = std::env::var("ECRECOVER_OUT").unwrap_or_else(|_| ".".into());
    let writer = sink::start(out_dir.as_ref())?;

    let result = Cli::<EthereumChainSpecParser>::parse_args().run_with_components::<CollectorNode>(
        |spec: Arc<ChainSpec>| {
            (collector_evm_config(spec.clone()), Arc::new(EthBeaconConsensus::new(spec)))
        },
        async |_builder, _ext| -> eyre::Result<()> {
            eyre::bail!("the node command is not supported; use re-execute")
        },
    );

    // Every executor, and so every inspector, is dropped by the time the command returns.
    writer.finish()?;
    result
}
