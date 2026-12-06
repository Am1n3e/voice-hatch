// Read the exact literal defaults that ConfigurationStore installs. Fail the
// build if the Swift source changes shape, instead of silently publishing stale examples.
import source from '../../../Sources/VoiceHatchCore/Configuration.swift?raw';
import cliSource from '../../../Sources/VoiceHatchCLI/main.swift?raw';

function block(text: string, label: string, expression: RegExp): string {
  const match = text.match(expression);
  if (!match) throw new Error(`Unable to read ${label} from application source`);
  const lines = match[1].split('\n');
  const indent = Math.min(...lines.filter(line => line.trim()).map(line => line.match(/^ */)![0].length));
  return lines.map(line => line.slice(indent)).join('\n');
}

export const defaultConfig = block(source, 'config.yaml', /public static let defaultConfig = """\n([\s\S]*?)\n\s*""" \+ "\\n"/);
export const generalProfile = block(source, 'general.yaml', /"general": """\n([\s\S]*?)\n\s*""" \+ "\\n"/);
export const slackProfile = block(source, 'slack.yaml', /"slack": """\n([\s\S]*?)\n\s*""" \+ "\\n"/);
export const cliHelp = block(cliSource, 'CLI help', /private let usage = """\n([\s\S]*?)\n\s*"""/);
