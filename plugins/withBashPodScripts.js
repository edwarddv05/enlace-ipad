// Los scripts que genera CocoaPods empiezan con #!/bin/sh pero usan bash
// ("function ..."). En macOS /bin/sh es bash; en Linux (x86sim dev build) es
// dash y fallan con "function: not found". Tras pod install se cambian a bash.
const fs = require('fs');
const path = require('path');
const { withDangerousMod } = require('expo/config-plugins');

const MARK = '# enlace: scripts de Pods con bash';

const hook = `
${MARK}
post_integrate do |installer|
  Dir.glob(File.join(installer.sandbox.root, 'Target Support Files', '**', '*.sh')).each do |f|
    s = File.read(f)
    File.write(f, s.sub(/\\A#!\\/bin\\/sh\\b/, '#!/bin/bash')) if s.start_with?('#!/bin/sh')
  end
end
`;

module.exports = (config) =>
  withDangerousMod(config, [
    'ios',
    (c) => {
      const file = path.join(c.modRequest.platformProjectRoot, 'Podfile');
      const podfile = fs.readFileSync(file, 'utf8');
      if (!podfile.includes(MARK)) fs.writeFileSync(file, podfile.trimEnd() + '\n' + hook);
      return c;
    },
  ]);
