import {
  BadRequestException,
  ConflictException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';
import { normalizeHandle, validateHandleFormat } from '../common/handle';
import {
  parseUtc,
  Profile,
  profilePatchToData,
  profileWire,
} from '../domain/wire';
import { Prisma } from '@prisma/client';
import { JwtStrategy } from '../auth/jwt.strategy';
import { PrismaService } from '../prisma/prisma.module';

@Injectable()
export class ProfilesService {
  constructor(private readonly prisma: PrismaService) {}

  /** Borra DE VERDAD la cuenta y sus datos (hasta dic-2026 solo los archivaba,
   * y la política promete borrarlos). Todo o nada, en una transacción.
   *
   * SQL crudo con `lower(col) = e` y NO `mode: 'insensitive'` de Prisma: ese
   * modo usa ILIKE, donde el `_` de un email es comodín — borrar `ana_b@x.com`
   * se llevaría también a `anaxb@x.com`.
   *
   * Las canchas que propuso quedan en el mapa, sin su nombre ni su email. Las
   * copias de seguridad vencen solas (90 días). */
  async deleteAccount(
    email: string,
    profileId: string,
    userId: string,
  ): Promise<{ ok: boolean; deleted: Record<string, number> }> {
    const e = email.trim().toLowerCase();
    if (!e) throw new BadRequestException('Cuenta sin email.');

    const deleted = await this.prisma.$transaction(
      async (tx) => {
        const profile = await tx.profile.findUnique({
          where: { id: profileId },
          select: { handle: true },
        });
        const handle = (profile?.handle ?? '').trim().toLowerCase();
        const out: Record<string, number> = {};

        // Pickups que creó: se van con su chat y todos sus mensajes.
        const mine = Prisma.sql`SELECT id FROM pickups WHERE lower(created_by) = ${e}`;
        out.messages = await tx.$executeRaw`
          DELETE FROM messages WHERE lower(email) = ${e} OR pickup_id IN (${mine})`;
        await tx.$executeRaw`
          DELETE FROM chats WHERE lower(created_by) = ${e} OR pickup_id IN (${mine})`;
        out.pickups = await tx.$executeRaw`
          DELETE FROM pickups WHERE lower(created_by) = ${e}`;
        // Pickups ajenos: sale de las listas de jugadores.
        await tx.$executeRaw`
          UPDATE pickups SET
            team_a_members = ARRAY(SELECT m FROM unnest(team_a_members) m WHERE lower(m) <> ${e}),
            team_b_members = ARRAY(SELECT m FROM unnest(team_b_members) m WHERE lower(m) <> ${e}),
            accepted_members = ARRAY(SELECT m FROM unnest(accepted_members) m WHERE lower(m) <> ${e}),
            declined_members = ARRAY(SELECT m FROM unnest(declined_members) m WHERE lower(m) <> ${e})
          WHERE EXISTS (
            SELECT 1 FROM unnest(team_a_members || team_b_members || accepted_members || declined_members) m
            WHERE lower(m) = ${e})`;

        // Publicaciones y comentarios, con los likes que cuelgan de ellos.
        const posts = Prisma.sql`SELECT id FROM court_posts WHERE lower(user_email) = ${e}`;
        const comments = Prisma.sql`
          SELECT id FROM post_comments WHERE lower(user_email) = ${e} OR post_id IN (${posts})`;
        await tx.$executeRaw`
          DELETE FROM comment_likes WHERE lower(user_email) = ${e} OR comment_id IN (${comments})`;
        await tx.$executeRaw`
          DELETE FROM post_likes WHERE lower(user_email) = ${e} OR post_id IN (${posts})`;
        out.comments = await tx.$executeRaw`
          DELETE FROM post_comments WHERE lower(user_email) = ${e} OR post_id IN (${posts})`;
        out.posts = await tx.$executeRaw`
          DELETE FROM court_posts WHERE lower(user_email) = ${e}`;
        out.reviews = await tx.$executeRaw`
          DELETE FROM reviews WHERE lower(user_email) = ${e}`;

        // Historial, respaldo y amistades (en los dos sentidos).
        out.matches = await tx.$executeRaw`DELETE FROM matches WHERE lower(email) = ${e}`;
        out.playSessions = await tx.$executeRaw`
          DELETE FROM play_sessions WHERE lower(email) = ${e}`;
        out.userData = await tx.$executeRaw`DELETE FROM user_data WHERE lower(email) = ${e}`;
        out.friends = await tx.$executeRaw`
          DELETE FROM friends WHERE lower(owner_email) = ${e} OR lower(friend_email) = ${e}
            OR (friend_email = '' AND ${handle} <> '' AND lower(friend_handle) = ${handle})`;
        // Su email en las listas de bloqueados de otros.
        await tx.$executeRaw`
          UPDATE user_data SET data = data - ${e}
          WHERE kind = 'blocked' AND jsonb_typeof(data) = 'array' AND jsonb_exists(data, ${e})`;

        // Canchas que propuso: son de la comunidad, quedan sin autor.
        out.courtsKept = await tx.$executeRaw`
          UPDATE courts SET created_by = '', created_by_clan = '', created_by_email = ''
          WHERE lower(created_by_email) = ${e}
            OR (created_by_email = '' AND ${handle} <> '' AND lower(created_by) = ${handle})`;

        out.profile = await tx.$executeRaw`
          DELETE FROM profiles WHERE id = ${profileId} OR lower(user_email) = ${e}`;
        out.user = await tx.$executeRaw`
          DELETE FROM users WHERE id = ${userId} OR lower(email) = ${e}`;
        return out;
      },
      { timeout: 20_000 },
    );

    // El JWT dura 30 días: que otro celu con esta cuenta no pueda seguir
    // escribiendo (volvería a subir el historial recién borrado).
    JwtStrategy.forget(userId);
    return { ok: true, deleted };
  }

  async getById(profileId: string): Promise<Profile> {
    const row = await this.prisma.profile.findUnique({
      where: { id: profileId },
    });
    if (!row) throw new NotFoundException('Perfil no encontrado.');
    return profileWire(row);
  }

  async update(profileId: string, patch: Record<string, any>): Promise<Profile> {
    const data = profilePatchToData(patch ?? {});
    const row = await this.prisma.profile.update({
      where: { id: profileId },
      data,
    });
    return profileWire(row);
  }

  /** Todos los perfiles (para resolver proponentes y presencia "jugando").
   * Mismo tope de 100 que tenía la query simple del gateway.
   * [fields] permite seleccionar solo campos específicos para reducir payload. */
  async getAll(fields?: string[]): Promise<Record<string, any>[]> {
    // Mapeo de nombres de wire → columnas de Prisma.
    const fieldMap: Record<string, string> = {
      pageId: 'id',
      name: 'name',
      handle: 'handle',
      phone: 'phone',
      city: 'city',
      lat: 'lat',
      lng: 'lng',
      avatar: 'avatar',
      position: 'position',
      height: 'height',
      games: 'games',
      courts: 'courts',
      streak: 'streak',
      points: 'exp', // clave de wire "points" -> columna "exp"
      rating: 'rating',
      userEmail: 'userEmail',
      birthdate: 'birthdate',
      clan: 'clan',
      avatarColor: 'avatarColor',
      clanTextColor: 'clanTextColor',
      clanFont: 'clanFont',
      avatarFrame: 'avatarFrame',
      badgeStyle: 'badgeStyle',
      title: 'title',
      level: 'level',
      unlockedBadges: 'unlockedBadges',
      playSeconds: 'playSeconds',
      playTimeByCourt: 'playTimeByCourt',
      shareStatus: 'shareStatus',
      shareCourt: 'shareCourt',
      shareTime: 'shareTime',
      playing: 'playing',
      playingCourtId: 'playingCourtId',
      playingSince: 'playingSince',
      lastPlayedCourtId: 'lastPlayedCourtId',
      lastPlayedAt: 'lastPlayedAt',
      showLastPlayed: 'showLastPlayed',
      clanJoinedAt: 'clanJoinedAt',
    };

    // Si se piden campos específicos, usar select; si no, traer todo.
    const select = fields
      ? Object.fromEntries(
          fields
            .filter((f) => fieldMap[f])
            .map((f) => [fieldMap[f], true]),
        )
      : undefined;

    const rows = await this.prisma.profile.findMany({
      where: { archived: false },
      take: 100,
      ...(select ? { select: { id: true, ...select } } : {}),
    });

    // Si se usó select, mapear manualmente; si no, usar profileWire.
    if (select) {
      return rows.map((r) => {
        const out: Record<string, any> = {};
        for (const [wireField, dbCol] of Object.entries(fieldMap)) {
          if (wireField === 'pageId') {
            out[wireField] = r.id;
          } else if ((r as any)[dbCol] !== undefined) {
            out[wireField] = (r as any)[dbCol];
          }
        }
        // Fechas ISO
        if (r.birthdate) out.birthdate = r.birthdate.toISOString();
        if (r.playingSince) out.playingSince = r.playingSince.toISOString();
        if (r.lastPlayedAt) out.lastPlayedAt = r.lastPlayedAt.toISOString();
        if (r.clanJoinedAt) out.clanJoinedAt = r.clanJoinedAt.toISOString();
        return out;
      });
    }

    return rows.map(profileWire);
  }

  /** Busca un perfil por handle exacto. Devuelve null si no existe. */
  async searchByHandle(handleRaw: string): Promise<Profile | null> {
    const handle = normalizeHandle(handleRaw);
    if (!handle) return null;
    const row = await this.prisma.profile.findFirst({
      where: { handle, archived: false },
    });
    return row ? profileWire(row) : null;
  }

  /** True si el handle ya lo tiene OTRO perfil (excluye el propio). */
  async isHandleTaken(handleRaw: string, excludeId: string): Promise<boolean> {
    const handle = normalizeHandle(handleRaw);
    const row = await this.prisma.profile.findFirst({
      where: { handle, archived: false, id: { not: excludeId } },
      select: { id: true },
    });
    return row !== null;
  }

  /** Define/cambia el handle con validación de formato y unicidad. */
  async setHandle(profileId: string, handleRaw: string): Promise<Profile> {
    const fmtErr = validateHandleFormat(handleRaw);
    if (fmtErr) throw new BadRequestException(fmtErr);
    const handle = normalizeHandle(handleRaw);
    if (await this.isHandleTaken(handle, profileId)) {
      throw new ConflictException('Ese handle ya está en uso. Probá con otro.');
    }
    const row = await this.prisma.profile.update({
      where: { id: profileId },
      data: { handle },
    });
    return profileWire(row);
  }

  /** Actualiza la presencia "jugando" del perfil. */
  async setPresence(
    profileId: string,
    playing: boolean,
    courtId: string,
    since: string | null,
  ): Promise<Profile> {
    const row = await this.prisma.profile.update({
      where: { id: profileId },
      data: {
        playing,
        playingCourtId: playing ? courtId : '',
        playingSince: playing && since ? parseUtc(since) : null,
      },
    });
    return profileWire(row);
  }
}
