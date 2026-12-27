import { Controller, Get, Module } from '@nestjs/common';

// TEMPORAL: interruptor de la prueba cerrada de Google Play. Con
// TEST_CAMPAIGN=1 la app les recuerda a los testers que no se salgan durante
// 14 días. Se quita junto con el recordatorio: ver
// docs/play-store/prueba-cerrada.md.
@Controller('testing')
class TestingController {
  @Get()
  status() {
    return { active: process.env.TEST_CAMPAIGN === '1' };
  }
}

@Module({ controllers: [TestingController] })
export class TestingModule {}
