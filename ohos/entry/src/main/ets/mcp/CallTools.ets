import { call, sim } from '@kit.TelephonyKit';
import {
  addProp,
  ArgReader,
  arr,
  bool,
  errorResult,
  integer,
  JsonSchema,
  messageOf,
  nullValue,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
  untrustedTextResult,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';
import { appRuntime } from '../data/AppRuntime';

interface PhoneAccountJson {
  account_id: number;
  sim_slot: number;
  display_name: string;
  carrier_name: string;
  default_for_calls: boolean;
}

function callPermissionError(error: Object): Error {
  const msg = messageOf(error);
  if (msg.toLowerCase().includes('permission') || msg.includes('201') || msg.includes('not support')) {
    return new Error('Calls permission is not granted');
  }
  return new Error(`Action failed: call action failed (${msg})`);
}

export class CallTools {
  register(handlers: Array<ToolHandler>): void {
    this.addTool(handlers, 'list_phone_accounts', 'Lists the active SIM phone accounts.', schemaObject(), async () => {
      const accounts = await this.listAccounts();
      return untrustedTextResult(JSON.stringify(accounts));
    });

    const simNumbersSchema = schemaObject();
    addProp(simNumbersSchema, 'confirm', bool('Must be true.'), true);
    this.addTool(handlers, 'get_sim_phone_numbers', 'Returns the phone numbers of the SIMs.', simNumbersSchema, async (args) => {
      const reader = new ArgReader(args);
      if (args['confirm'] !== true) {
        throw new Error('confirm: must be true, set ONLY after the user explicitly asked for this');
      }
      const accounts = await this.listAccounts();
      const sims: Array<Object> = [];
      for (let i = 0; i < accounts.length; i++) {
        const account = accounts[i];
        let number: string | null = null;
        try {
          const info = await sim.getSimAccountInfo(account.sim_slot);
          if (info.showNumber !== undefined && info.showNumber.length > 0) {
            number = info.showNumber;
          }
        } catch (error) {
          number = null;
        }
        const item: Record<string, Object> = {};
        item['account_id'] = account.account_id;
        item['sim_slot'] = account.sim_slot;
        item['phone_number'] = number as Object;
        sims.push(item as Object);
      }
      const result: Record<string, Object> = {};
      result['sims'] = sims;
      return untrustedTextResult(JSON.stringify(result));
    });

    this.addTool(handlers, 'get_call_state', 'Returns the current call state.', schemaObject(), async () => {
      const result: Record<string, Object> = {};
      try {
        const state = await call.getCallState();
        let stateName = 'idle';
        if (state === call.CallState.CALL_STATE_RINGING) stateName = 'ringing';
        else if (state === call.CallState.CALL_STATE_OFFHOOK || state === call.CallState.CALL_STATE_ANSWERED) stateName = 'in_call';
        result['state'] = stateName;
      } catch (error) {
        throw callPermissionError(error as Object);
      }
      result['account_id'] = nullValue();
      result['sim_slot'] = nullValue();
      result['number'] = nullValue();
      result['contact'] = nullValue();
      return untrustedTextResult(JSON.stringify(result));
    });

    const placeSchema = schemaObject();
    addProp(placeSchema, 'number', str('Number to call.'), true);
    addProp(placeSchema, 'idempotency_key', str('Idempotency key.'), true);
    addProp(placeSchema, 'confirm', bool('Must be true.'), true);
    addProp(placeSchema, 'account_id', integer('SIM account id.'), false);
    addProp(placeSchema, 'speaker', bool('Starts on speakerphone.'), false);
    this.addTool(handlers, 'place_call', 'Places a phone call.', placeSchema, async (args) => {
      const reader = new ArgReader(args);
      const number = reader.requireString('number');
      if (number.trim().length === 0) throw new Error('number: must not be blank');
      if (args['confirm'] !== true) {
        throw new Error('confirm: must be true, set ONLY after the user explicitly asked for this');
      }
      const key = reader.requireString('idempotency_key');
      if (key.length < 1 || key.length > 200) throw new Error('idempotency_key: must be between 1 and 200 characters');
      reader.optionalIntOrUndefined('account_id');
      reader.optionalBool('speaker', false);
      const fingerprint = JSON.stringify(args);
      const existing = appRuntime.idempotency.get(key);
      if (existing !== undefined) {
        if (existing.fingerprint !== fingerprint) {
          throw new Error('idempotency_key was already used with different arguments');
        }
        return textContent(existing.resultJson);
      }
      try {
        await call.makeCall(appRuntime.requireContext(), number);
      } catch (error) {
        throw callPermissionError(error as Object);
      }
      await new Promise<void>((resolve) => setTimeout(() => resolve(), 300));
      let status = 'requested';
      let hint: Object | null = null;
      try {
        const state = await call.getCallState();
        if (state === call.CallState.CALL_STATE_OFFHOOK || state === call.CallState.CALL_STATE_ANSWERED || state === call.CallState.CALL_STATE_RINGING) {
          status = 'dialing';
        } else {
          hint = 'Android accepted the request but no call started: the phone may be waiting for the user (for example the SIM choice or an emergency number) or the call failed. Check with android_get_call_state.' as Object;
        }
      } catch (error) {
        hint = 'Android accepted the request but no call started: check with android_get_call_state.' as Object;
      }
      const result: Record<string, Object> = {};
      result['status'] = status;
      if (hint !== null) result['hint'] = hint;
      const json = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, json);
      return textContent(json);
    });

    this.registerSimpleCallAction(handlers, 'answer_call', 'Answers a ringing call.', 'ringing', 'answered');
    this.registerSimpleCallAction(handlers, 'reject_call', 'Rejects a ringing call.', 'ringing', 'rejected');
    this.registerSimpleCallAction(handlers, 'end_call', 'Ends the current call.', 'in_call', 'ended');

    const logSchema = schemaObject();
    addProp(logSchema, 'number', str('Number to search for.'), false);
    addProp(logSchema, 'types', arr(str(), 'Call types.'), false);
    addProp(logSchema, 'from', str('Included ISO 8601 start.'), false);
    addProp(logSchema, 'to', str('Excluded ISO 8601 end.'), false);
    addProp(logSchema, 'limit', integer('Calls per page.', 1, 200), false);
    addProp(logSchema, 'offset', integer('Calls to skip.', 0), false);
    this.addTool(handlers, 'search_call_log', 'Searches the call log.', logSchema, async (args) => {
      const reader = new ArgReader(args);
      reader.optionalString('number', '');
      const types = reader.has('types') ? reader.requireStringArray('types') : [];
      const allowed = ['incoming', 'outgoing', 'missed', 'rejected', 'blocked', 'answered_elsewhere'];
      for (let i = 0; i < types.length; i++) {
        if (!allowed.includes(types[i])) {
          throw new Error(`types[${i}]: must be incoming, outgoing, missed, rejected, blocked or answered_elsewhere`);
        }
      }
      reader.optionalStringOrUndefined('from');
      reader.optionalStringOrUndefined('to');
      const limit = reader.optionalInt('limit', 50);
      const offset = reader.optionalInt('offset', 0);
      if (limit < 1 || limit > 200) throw new Error('limit: must be between 1 and 200');
      if (offset < 0) throw new Error('offset: must be 0 or more');
      throw new Error('The call log could not be read: HarmonyOS does not expose call log data to third-party apps');
    });
  }

  private async listAccounts(): Promise<Array<PhoneAccountJson>> {
    let defaultSlot = -1;
    try {
      defaultSlot = await sim.getDefaultVoiceSlotId();
    } catch (error) {
      defaultSlot = -1;
    }
    const accounts: Array<PhoneAccountJson> = [];
    for (let slot = 0; slot < 2; slot++) {
      try {
        const info = await sim.getSimAccountInfo(slot);
        if (!info.isActive) continue;
        let carrier = '';
        try {
          carrier = await sim.getSimSpn(slot);
        } catch (error) {
          carrier = '';
        }
        accounts.push({
          account_id: info.simId,
          sim_slot: info.slotIndex,
          display_name: info.showName !== undefined && info.showName.length > 0 ? info.showName : `SIM ${slot + 1}`,
          carrier_name: carrier,
          default_for_calls: slot === defaultSlot,
        });
      } catch (error) {
        if (slot === 0 && accounts.length === 0) {
          const msg = messageOf(error as Object);
          if (msg.toLowerCase().includes('permission') || msg.includes('201') || msg.includes('not support')) {
            throw new Error('Calls permission is not granted');
          }
        }
      }
    }
    return accounts;
  }

  private registerSimpleCallAction(handlers: Array<ToolHandler>, name: string, description: string, requiredState: string, resultState: string): void {
    const schema = schemaObject();
    addProp(schema, 'confirm', bool('Must be true.'), true);
    this.addTool(handlers, name, description, schema, async (args) => {
      if (args['confirm'] !== true) {
        throw new Error('confirm: must be true, set ONLY after the user explicitly asked for this');
      }
      let stateName = 'idle';
      try {
        const state = await call.getCallState();
        if (state === call.CallState.CALL_STATE_RINGING) stateName = 'ringing';
        else if (state === call.CallState.CALL_STATE_OFFHOOK || state === call.CallState.CALL_STATE_ANSWERED) stateName = 'in_call';
      } catch (error) {
        throw callPermissionError(error as Object);
      }
      if (requiredState === 'ringing' && stateName !== 'ringing') {
        throw new Error(name === 'answer_call' || name === 'reject_call' ? 'No call is ringing' : 'No call in progress');
      }
      if (requiredState === 'in_call' && stateName === 'ringing') {
        throw new Error('A call is ringing: use android_answer_call, or android_reject_call when no other call is in progress');
      }
      if (requiredState === 'in_call' && stateName !== 'in_call') {
        throw new Error('No call in progress');
      }
      try {
        if (name === 'answer_call') {
          await new Promise<void>((resolve, reject) => {
            call.answerCall((err: Object) => err ? reject(err) : resolve());
          });
        } else if (name === 'reject_call') {
          await new Promise<void>((resolve, reject) => {
            call.rejectCall((err: Object) => err ? reject(err) : resolve());
          });
        } else {
          await new Promise<void>((resolve, reject) => {
            call.hangUpCall((err: Object) => err ? reject(err) : resolve());
          });
        }
      } catch (error) {
        throw callPermissionError(error as Object);
      }
      const result: Record<string, Object> = {};
      result['status'] = resultState;
      return textContent(JSON.stringify(result));
    });
  }

  private addTool(handlers: Array<ToolHandler>, name: string, description: string, schema: JsonSchema, handler: (args: Record<string, Object>) => Promise<CallToolResult>): void {
    handlers.push(new ToolHandler(
      new ToolDefinition(name, description, toToolSchema(schema)),
      async (args: Record<string, Object>): Promise<CallToolResult> => {
        try {
          return await handler(args);
        } catch (error) {
          return errorResult(messageOf(error as Object));
        }
      },
    ));
  }
}
