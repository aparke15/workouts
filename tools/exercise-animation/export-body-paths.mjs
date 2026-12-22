import { writeFileSync } from 'node:fs';
import { exerciseContours } from '../../src/ui/exerciseContours.ts';

const data = JSON.stringify(exerciseContours());
if (process.argv[2]) writeFileSync(process.argv[2], data);
else process.stdout.write(data);
