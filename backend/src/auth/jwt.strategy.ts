import { Injectable, UnauthorizedException } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { PassportStrategy } from '@nestjs/passport';
import { ExtractJwt, Strategy } from 'passport-jwt';
import { PrismaService } from '../prisma/prisma.module';

export interface JwtPayload {
  sub: string; // pageId del usuario (base Usuarios)
  email: string;
  profileId: string;
  isAdmin: boolean;
}

/** Usuario autenticado, disponible como req.user (y vía @CurrentUser()). */
export type AuthUser = JwtPayload;

@Injectable()
export class JwtStrategy extends PassportStrategy(Strategy) {
  constructor(
    config: ConfigService,
    private readonly prisma: PrismaService,
  ) {
    super({
      jwtFromRequest: ExtractJwt.fromAuthHeaderAsBearerToken(),
      ignoreExpiration: false,
      secretOrKey: config.get<string>('JWT_SECRET') ?? 'dev-secret',
    });
  }

  // Usuarios que existían en la última consulta (id → vence en ms). Evita una
  // consulta por request. Solo se guardan los que existen.
  private static readonly alive = new Map<string, number>();
  private static readonly ALIVE_MS = 5 * 60_000;

  /** La cuenta se borró: sus tokens dejan de servir ya. */
  static forget(userId: string): void {
    JwtStrategy.alive.delete(userId);
  }

  async validate(payload: JwtPayload): Promise<AuthUser> {
    const now = Date.now();
    if ((JwtStrategy.alive.get(payload.sub) ?? 0) > now) return payload;
    let user: { id: string } | null;
    try {
      user = await this.prisma.user.findFirst({
        where: { OR: [{ id: payload.sub }, { email: payload.email }] },
        select: { id: true },
      });
    } catch {
      // Base caída: no convertirlo en 401, que en la app cierra la sesión.
      return payload;
    }
    if (!user) throw new UnauthorizedException('La cuenta ya no existe.');
    if (JwtStrategy.alive.size > 5000) JwtStrategy.alive.clear();
    JwtStrategy.alive.set(payload.sub, now + JwtStrategy.ALIVE_MS);
    return payload;
  }
}
