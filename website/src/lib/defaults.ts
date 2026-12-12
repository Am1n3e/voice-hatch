// Read the exact default YAML files that VoiceHatch installs, plus CLI help text.
import defaultConfigRaw from '../../../Sources/VoiceHatchCore/Defaults/config.yaml?raw';
import agentProfileRaw from '../../../Sources/VoiceHatchCore/Defaults/profiles/agent.yaml?raw';
import generalProfileRaw from '../../../Sources/VoiceHatchCore/Defaults/profiles/general.yaml?raw';
import slackProfileRaw from '../../../Sources/VoiceHatchCore/Defaults/profiles/slack.yaml?raw';
import cliSource from '../../../Sources/VoiceHatchCLI/main.swift?raw';

function block(text: string, label: string, expression: RegExp): string {
  const match = text.match(expression);
  if (!match) throw new Error(`Unable to read ${label} from application source`);
  const lines = match[1].split('\n');
  const indent = Math.min(...lines.filter(line => line.trim()).map(line => line.match(/^ */)![0].length));
  return lines.map(line => line.slice(indent)).join('\n');
}

export const defaultConfig = defaultConfigRaw.trimEnd();
export const agentProfile = agentProfileRaw.trimEnd();
export const generalProfile = generalProfileRaw.trimEnd();
export const slackProfile = slackProfileRaw.trimEnd();
export const cliHelp = block(cliSource, 'CLI help', /private let usage = """\n([\s\S]*?)\n\s*"""/);
