//! Inspector that records every call to the ecrecover precompile and the frames enclosing one.

use crate::sink::{self, Batch};
use alloy_primitives::{address, hex::encode_prefixed as hex, Address, Bytes, Log, B256, U256};
use evm2::{
    interpreter::{Interpreter, Message, MessageKind, MessageResult},
    BaseEvmTypes, EvmFeatures, Inspector, InspectorConfig, LoadError,
};
use std::fmt::Write;

const ECRECOVER: Address = address!("0x0000000000000000000000000000000000000001");
/// Hand rows to the writer once this many bytes are buffered, to bound memory per block.
const FLUSH_BYTES: usize = 1 << 20;

type T = BaseEvmTypes;

struct Frame {
    seq: u32,
    /// `None` for the transaction's top-level frame.
    parent_seq: Option<u32>,
    depth: u16,
    kind: MessageKind,
    /// `msg.sender` as the frame's code sees it; under DELEGATECALL, the parent's own caller.
    caller: Address,
    address: Address,
    /// Where the frame's code came from: the implementation under DELEGATECALL, and the
    /// delegate for an EIP-7702 delegated account.
    code_address: Address,
    gas_limit: u64,
    value: U256,
    /// Hash of the code this frame ran, set when the frame first calls out. Every frame with
    /// an ecrecover call beneath it has called out, so those always have it.
    code_hash: Option<B256>,
    /// The exact calldata, or initcode for a create.
    input: Bytes,
    is_ecrecover: bool,
    /// Events this frame emitted itself, in order, each with its `log_seq`.
    logs: Vec<(u32, Log)>,
    /// Whether a call to ecrecover happened in this frame or below it.
    has_ecrecover: bool,
}

/// Lives as long as one EVM, which re-execute creates per block.
pub struct Collector {
    block: Option<u64>,
    tx_index: u32,
    tx_origin: Address,
    tx_to: Address,
    frame_seq: u32,
    /// Logs emitted so far in the transaction, by any frame, reverted or not.
    log_seq: u32,
    stack: Vec<Frame>,
    batch: Batch,
}

impl Default for Collector {
    fn default() -> Self {
        Self {
            block: None,
            tx_index: 0,
            tx_origin: Address::ZERO,
            tx_to: Address::ZERO,
            frame_seq: 0,
            log_seq: 0,
            stack: Vec::new(),
            batch: Batch::default(),
        }
    }
}

impl Collector {
    fn enter(&mut self, interp: &mut Interpreter<'_, '_, T>, message: &Message<T>) {
        if message.depth == 0 {
            // Each transaction starts with exactly one depth-0 message; system calls are not
            // inspected, so counting these per block gives the transaction index.
            let evm = interp.host();
            let block = evm.block().number.saturating_to::<u64>();
            if self.block == Some(block) {
                self.tx_index += 1;
            } else {
                self.block = Some(block);
                self.tx_index = 0;
            }
            self.tx_origin = evm.tx_env().origin;
            self.tx_to = message.call_target;
            self.frame_seq = 0;
            self.log_seq = 0;
            self.stack.clear();
        } else {
            self.frame_seq += 1;
        }
        // For a message from a running frame, `interp` is that frame.
        if message.depth > 0 {
            if let Some(parent) = self.stack.last_mut() {
                parent.code_hash.get_or_insert_with(|| interp.original_bytecode_hash());
            }
        }
        // Copied for every frame, because which frames end up with an ecrecover call beneath
        // them, such as `permit(...)`, is only known when they end. A call's input is a range of
        // the caller's memory, which is `interp`'s; `Evm::message_input` is only for precompiles
        // and yields nothing for other frames here.
        let input = message.input.to_bytes(interp.memory());
        let parent_seq = self.stack.last().map(|parent| parent.seq);
        self.stack.push(Frame {
            seq: self.frame_seq,
            parent_seq,
            depth: message.depth,
            kind: message.kind,
            caller: message.caller,
            address: message.destination,
            code_address: message.code_address,
            gas_limit: message.gas_limit,
            value: message.value,
            code_hash: None,
            input,
            is_ecrecover: message.call_target == ECRECOVER,
            has_ecrecover: false,
            logs: Vec::new(),
        });
    }

    fn exit(&mut self, interp: &mut Interpreter<'_, '_, T>, result: &MessageResult<T>) {
        let Some(frame) = self.stack.pop() else { return };
        let block = self.block.unwrap_or_default();
        let gas_left = result.gas.remaining();

        if frame.is_ecrecover {
            // The calling frame ran in `address`'s context with `code_address`'s code; they
            // differ under DELEGATECALL. `frame.caller` is not used: for a DELEGATECALL straight
            // to 0x01 it is the parent's own caller. A transaction sent to 0x01 has no parent.
            let parent = self.stack.last();
            let caller = parent.map_or(frame.caller, |parent| parent.address);
            let code_address = parent.map(|parent| hex(parent.code_address)).unwrap_or_default();
            let host = interp.host();
            let signer_warm = match result.output.len() {
                // Accounts have no warm or cold state before Berlin (EIP-2929).
                32 if host.feature(EvmFeatures::EIP2929) => {
                    let signer = Address::from_slice(&result.output[12..]);
                    // Neither check loads an account that isn't loaded yet, so the state and the
                    // block access list are unchanged: a prewarmed account is warm, and
                    // `account_with_skip` returns a loaded account or skips a cold one.
                    let warm = host.state().prewarm_set().is_warm(&signer)
                        || match host.state_mut().account_with_skip(&signer, true) {
                            Ok(account) => account.is_warm(),
                            Err(LoadError::ColdLoadSkipped) => false,
                            Err(LoadError::Database(err)) => panic!("database error: {err}"),
                        };
                    if warm { "1" } else { "0" }
                }
                _ => "",
            };
            let _ = writeln!(
                self.batch.calls,
                "{block}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{:?}\t{}\t{}\t{}\t{}\t{:?}\t{}\t{signer_warm}",
                self.tx_index,
                frame.seq,
                frame.parent_seq.map(|seq| seq.to_string()).unwrap_or_default(),
                frame.depth,
                hex(self.tx_origin),
                hex(self.tx_to),
                hex(caller),
                code_address,
                frame.kind,
                frame.value,
                hex(&frame.input),
                frame.gas_limit,
                frame.gas_limit.saturating_sub(gas_left),
                result.stop,
                hex(&result.output),
            );
        } else if frame.has_ecrecover {
            let _ = writeln!(
                self.batch.frames,
                "{block}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{:?}\t{}\t{}\t{gas_left}\t{:?}\t{}",
                self.tx_index,
                frame.seq,
                frame.parent_seq.map(|seq| seq.to_string()).unwrap_or_default(),
                frame.depth,
                hex(frame.caller),
                hex(frame.address),
                hex(frame.code_address),
                frame.code_hash.map(hex).unwrap_or_default(),
                frame.kind,
                frame.value,
                frame.gas_limit,
                result.stop,
                hex(&frame.input),
            );
            for (log_seq, log) in &frame.logs {
                let topics: Vec<String> = log.topics().iter().map(hex).collect();
                let _ = writeln!(
                    self.batch.logs,
                    "{block}\t{}\t{}\t{log_seq}\t{}\t{}",
                    self.tx_index,
                    frame.seq,
                    topics.join(","),
                    hex(&log.data.data),
                );
            }
        }

        if frame.is_ecrecover || frame.has_ecrecover {
            if let Some(parent) = self.stack.last_mut() {
                parent.has_ecrecover = true;
            }
        }
        if self.batch.calls.len() + self.batch.frames.len() + self.batch.logs.len() > FLUSH_BYTES {
            sink::send(std::mem::take(&mut self.batch));
        }
    }
}

impl Inspector<T> for Collector {
    fn inspector_config(&self) -> InspectorConfig {
        // No per-opcode hooks; call, create and log hooks still run. The default config calls
        // `step` around every instruction, which slows execution a lot for nothing.
        InspectorConfig::without_steps()
    }

    fn log(&mut self, log: &Log, _host: &mut evm2::Evm<'_, T>) {
        // The frame on top of the stack is the one running LOG. Events of reverted frames are
        // kept too; they made it into the receipt only if no frame on the path to the top reverted.
        if let Some(frame) = self.stack.last_mut() {
            frame.logs.push((self.log_seq, log.clone()));
        }
        self.log_seq += 1;
    }

    fn call(
        &mut self,
        interp: &mut Interpreter<'_, '_, T>,
        message: &mut Message<T>,
    ) -> Option<MessageResult<T>> {
        self.enter(interp, message);
        None
    }

    fn call_end(
        &mut self,
        interp: &mut Interpreter<'_, '_, T>,
        _message: &Message<T>,
        result: &mut MessageResult<T>,
    ) {
        self.exit(interp, result);
    }

    fn create(
        &mut self,
        interp: &mut Interpreter<'_, '_, T>,
        message: &mut Message<T>,
    ) -> Option<MessageResult<T>> {
        self.enter(interp, message);
        None
    }

    fn create_end(
        &mut self,
        interp: &mut Interpreter<'_, '_, T>,
        _message: &Message<T>,
        result: &mut MessageResult<T>,
    ) {
        self.exit(interp, result);
    }
}

impl Drop for Collector {
    fn drop(&mut self) {
        if !self.batch.calls.is_empty() || !self.batch.frames.is_empty() {
            sink::send(std::mem::take(&mut self.batch));
        }
    }
}
