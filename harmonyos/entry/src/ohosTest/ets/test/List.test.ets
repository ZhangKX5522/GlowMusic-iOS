import lumiaPhase1And2Tests from './LumiaPhase1And2.test';
import lumiaPhase3Tests from './LumiaPhase3.test';
import lumiaPhase4Tests from './LumiaPhase4.test';
import lumiaPhase5Tests from './LumiaPhase5.test';
import lumiaPhase6Tests from './LumiaPhase6.test';
import lumiaPhase7Tests from './LumiaPhase7.test';

export default function testsuite(): void {
  lumiaPhase1And2Tests();
  lumiaPhase3Tests();
  lumiaPhase4Tests();
  lumiaPhase5Tests();
  lumiaPhase6Tests();
  lumiaPhase7Tests();
}
