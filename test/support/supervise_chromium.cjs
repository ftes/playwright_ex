// CD-057 needs a browser launched without a Playwright connection. The preloaded
// exit_on_stdin_eof.js runs this exit handler even when the BEAM is killed.
const { spawn } = require('node:child_process');
const [executable, ...args] = process.argv.slice(2);
const browser = spawn(executable, args, { detached: true, stdio: ['ignore', 'inherit', 'inherit'] });
process.on('exit', () => {
  if (!browser.pid)
    return;
  try {
    process.kill(-browser.pid, 'SIGKILL');
  } catch (error) {
    if (error.code !== 'ESRCH')
      throw error;
  }
});
