// This entry is bundled against the verified T3 source at build time only.
import {
  ClientSettingsSchema, DEFAULT_CLIENT_SETTINGS, ProviderApprovalDecision, RuntimeMode,
  PullRequestChecksState, PullRequestReviewDecision, PullRequestMergeMethod,
  PROVIDER_SEND_TURN_MAX_ATTACHMENTS, PROVIDER_SEND_TURN_MAX_IMAGE_BYTES,
  PROVIDER_SEND_TURN_MAX_INPUT_CHARS, ORCHESTRATION_PROTOCOL_VERSION,
} from '@t3tools/contracts'
import { IMAGE_ATTACHMENT_MAX_EDGE } from './t3/packages/client-runtime/src/imageAttachmentSize.ts'
import { WsRpcClientGroup } from './t3/packages/client-runtime/src/rpc/clientGroup.ts'
import { createThreadEnvironmentAtoms } from './t3/packages/client-runtime/src/state/threadCommands.ts'
import { EMPTY_SHELL_STATE } from './t3/packages/client-runtime/src/state/shell.ts'
import { workspaceCommands } from './src/workspaceCommands.ts'
import { Atom } from 'effect/reactivity'
import * as Layer from 'effect/Layer'
import { RpcSchema } from 'effect/rpc'
import { decodeUnknownSync, toJsonSchemaDocument } from 'effect/Schema'
import {
  FollowUpChoice, TaskCapability, TaskSection, TaskStartCheckout, statusLabels, SettledPage,
  MessageRole, records, page, snapshot, pullRequestStates,
} from './src/presentation.ts'

export const checkSnapshot = decodeUnknownSync(snapshot)
export const checkPage = decodeUnknownSync(page)
export const rpcModes = new Map(Array.from(WsRpcClientGroup.requests, ([name, rpc]) =>
  [name, RpcSchema.isStreamSchema(rpc.successSchema) ? 'watch' : 'call'] as const))

// Inspect the same command definitions as environment.ts. No atoms are
// mounted, and the build never opens a connection or runs a command.
export function commandNames() {
  const runtime = Atom.runtime(Layer.empty)
  const snapshot = Atom.make(null)
  const thread = createThreadEnvironmentAtoms(runtime, () => snapshot,
    () => Atom.make(EMPTY_SHELL_STATE.status), () => Atom.make(EMPTY_SHELL_STATE.commandHistory))
  const commands = { ...thread, ...workspaceCommands(runtime, snapshot) }
  return new Set(Object.entries(commands).flatMap(([name, command]) =>
    typeof command?.run === 'function' ? [name] : []))
}

function enumeration(name: string, values: readonly string[], labels?: Record<string, string>) {
  const cases = values.map(value => {
    const id = value.replace(/-([a-z])/g, (_, c) => c.toUpperCase())
    return '    case ' + id + ' = ' + JSON.stringify(labels?.[value] ?? value)
  })
  return 'nonisolated enum ' + name + ': String, Codable, Sendable, CaseIterable {\n' + cases.join('\n') + '\n}'
}

// Named schema references are shared between generated records and the
// existing Swift leaf types. Fail at upgrade time on an unsupported shape.
function swiftType(field) {
  if (field.$ref) return field.$ref.split('/').at(-1)
  if (field.type === 'array') return '[' + swiftType(field.items) + ']'
  if (field.type === 'object' && field.additionalProperties)
    return '[String: ' + swiftType(field.additionalProperties) + ']'
  const scalar = { string: 'String', integer: 'Int', boolean: 'Bool', number: 'Double' }[field.type]
  if (!scalar) throw Error('Unsupported presentation field ' + JSON.stringify(field))
  return scalar
}
function record(contract) {
  const { schema, definitions } = toJsonSchemaDocument(contract)
  const name = swiftType(schema)
  const shape = definitions[name]
  const fields = Object.entries(shape.properties).map(([key, field]) => {
    const types = (field.anyOf ?? [field]).filter(v => v.type !== 'null')
    if (types.length !== 1) throw Error('Unsupported T3 field ' + name + '.' + key)
    const required = shape.required?.includes(key) && !field.anyOf?.some(v => v.type === 'null')
    return '    var ' + key + ': ' + swiftType(types[0]) + (required ? '' : '?')
  })
  const identifiable = shape.properties.id ? ', Identifiable' : ''
  return 'nonisolated struct ' + name + ': Codable, Sendable, Hashable' + identifiable + ' {\n' + fields.join('\n') + '\n}'
}

const followUp = toJsonSchemaDocument(ClientSettingsSchema.fields.followUpBehavior).schema
const header = '// Generated from T3 contracts by runtime/swift.ts. Run npm --prefix runtime run build.'
export const swift = [
  header,
  'import Foundation',
  enumeration('PermissionMode', RuntimeMode.literals),
  enumeration('ProviderApprovalDecision', ProviderApprovalDecision.literals),
  enumeration('AgentThreadStatus', Object.keys(statusLabels), statusLabels),
  enumeration('TaskStartCheckout', TaskStartCheckout.literals),
  enumeration('FollowUpChoice', FollowUpChoice.literals),
  enumeration('TaskCapability', TaskCapability.literals),
  enumeration('TaskSection', TaskSection.literals),
  enumeration('SettledPage', SettledPage.literals),
  enumeration('MessageRole', MessageRole.literals),
  enumeration('PullRequestState', pullRequestStates.literals),
  enumeration('PullRequestChecks', PullRequestChecksState.literals),
  enumeration('PullRequestReview', PullRequestReviewDecision.literals),
  enumeration('PullRequestMergeMethod', PullRequestMergeMethod.literals),
  ...records.map(record),
].join('\n').replaceAll('\nnonisolated', '\n\nnonisolated') + '\n'

export const defaults = [
  header,
  'nonisolated let t3OrchestrationProtocol = ' + ORCHESTRATION_PROTOCOL_VERSION,
  enumeration('SendMode', followUp.anyOf.find(s => s.enum).enum),
  'nonisolated enum T3ComposerDefaults {',
  '    static let followUpBehavior = SendMode.' + DEFAULT_CLIENT_SETTINGS.followUpBehavior,
  '    static let imageMaxEdge = ' + IMAGE_ATTACHMENT_MAX_EDGE,
  '    static let imageMaxBytes = ' + PROVIDER_SEND_TURN_MAX_IMAGE_BYTES,
  '    static let attachmentLimit = ' + PROVIDER_SEND_TURN_MAX_ATTACHMENTS,
  '    static let inputMaxCharacters = ' + PROVIDER_SEND_TURN_MAX_INPUT_CHARS,
  '}',
].join('\n').replaceAll('\nnonisolated', '\n\nnonisolated') + '\n'
