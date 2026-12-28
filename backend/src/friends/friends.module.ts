import {
  BadRequestException,
  Body,
  Controller,
  Delete,
  ForbiddenException,
  Get,
  Header,
  HttpCode,
  Injectable,
  Module,
  Param,
  Post,
  Redirect,
  UseGuards,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Profile as DbProfile, User as DbUser } from '@prisma/client';
import { IsEmail, IsString, MaxLength } from 'class-validator';
import { createHmac, timingSafeEqual } from 'crypto';
import { CurrentUser } from '../auth/current-user.decorator';
import { JwtAuthGuard } from '../auth/jwt-auth.guard';
import { AuthUser } from '../auth/jwt.strategy';
import { Friend, friendWire } from '../domain/wire';
import { PrismaService } from '../prisma/prisma.module';

const APP_PACKAGE = 'com.buschfranco.oneofone';
const PLAY_URL = `https://play.google.com/store/apps/details?id=${APP_PACKAGE}`;

/** Huellas SHA-256 de las firmas de la app. Android solo abre la app con el
 * link del QR si la firma instalada está en esta lista. */
const APP_CERTS = [
  // Clave de subida: los APK compilados acá.
  '32:D4:C4:AB:04:79:73:A3:98:CE:FE:C7:5F:DE:84:1F:95:13:E6:8D:9E:AA:9D:91:98:49:B9:60:F7:FE:5F:78',
  // Play App Signing: la app bajada de Play Store (`play.py certs`).
  'F2:52:D3:CC:07:C0:3C:23:60:0B:34:71:A1:5F:8D:E3:AD:9F:9B:AD:4B:E1:CC:05:7F:D4:CE:0E:A8:A5:DD:6C',
];

const INVITE_MINUTES = 10;

class AddFriendDto {
  @IsString() friendHandle!: string;
  @IsString() friendName!: string;
  @IsEmail() friendEmail!: string;
}

class AcceptInviteDto {
  @IsString() @MaxLength(200) token!: string;
}

type Player = { user: DbUser; profile: DbProfile };

@Injectable()
class FriendsService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly config: ConfigService,
  ) {}

  async list(ownerEmail: string): Promise<Friend[]> {
    const rows = await this.prisma.friend.findMany({
      where: { ownerEmail, archived: false },
    });
    return rows.map(friendWire);
  }

  async add(ownerEmail: string, dto: AddFriendDto): Promise<Friend> {
    const row = await this.prisma.friend.create({
      data: {
        ownerEmail,
        friendHandle: dto.friendHandle,
        friendName: dto.friendName,
        friendEmail: dto.friendEmail,
      },
    });
    return friendWire(row);
  }

  // ── Invitación por QR ─────────────────────────────────────────────────────
  // El QR lleva un link firmado y con vencimiento. La firma es lo que permite
  // agregar a los DOS sin pedir aceptación: prueba que el dueño mostró su
  // código. Con el handle solo, cualquiera podría meterse en la lista de otro
  // (y ver cuándo y dónde está jugando).

  async createInvite(me: AuthUser): Promise<{ url: string; expiresIn: number }> {
    const self = await this.player(me.sub, me.email);
    if (!self) throw new BadRequestException('La cuenta no existe.');
    const exp = Math.floor(Date.now() / 1000) + INVITE_MINUTES * 60;
    const body = `${self.user.id}.${exp.toString(36)}`;
    const base =
      this.config.get<string>('PUBLIC_URL') ?? 'https://api.buschfranco.com';
    return {
      url: `${base}/amigo/${body}.${this.signInvite(body)}`,
      expiresIn: INVITE_MINUTES * 60,
    };
  }

  /** Quién invita: la app lo muestra antes de confirmar. */
  async inviteInfo(me: AuthUser, token: string) {
    const { other } = await this.resolveInvite(me, token);
    const mine = await this.link(me.email, other.user.email);
    return {
      name: other.profile.name,
      handle: other.profile.handle,
      already: !!mine,
    };
  }

  /** Quedan amigos los dos. Repetirlo no duplica. */
  async acceptInvite(me: AuthUser, token: string): Promise<Friend> {
    const { self, other } = await this.resolveInvite(me, token);
    const friend = await this.addOnce(self.user.email, other);
    await this.addOnce(other.user.email, self);
    return friendWire(friend);
  }

  private signInvite(body: string): string {
    const secret = this.config.get<string>('JWT_SECRET') ?? 'dev-secret';
    // El prefijo separa esta firma de cualquier otro uso del mismo secreto.
    return createHmac('sha256', secret)
      .update(`friend-invite:${body}`)
      .digest('base64url')
      .slice(0, 22);
  }

  private async resolveInvite(
    me: AuthUser,
    token: string,
  ): Promise<{ self: Player; other: Player }> {
    const [userId, exp, sig, ...rest] = token.split('.');
    const expected = Buffer.from(this.signInvite(`${userId}.${exp}`));
    const got = Buffer.from(sig ?? '');
    if (
      rest.length > 0 ||
      got.length !== expected.length ||
      !timingSafeEqual(got, expected) ||
      parseInt(exp, 36) * 1000 < Date.now()
    ) {
      throw new BadRequestException('El código venció o no es válido.');
    }
    const [self, other] = await Promise.all([
      this.player(me.sub, me.email),
      this.player(userId),
    ]);
    if (!self || !other) {
      throw new BadRequestException('El código venció o no es válido.');
    }
    if (self.user.id === other.user.id) {
      throw new BadRequestException('Es tu propio código.');
    }
    if (
      (await this.hasBlocked(self.user.email, other.user.email)) ||
      (await this.hasBlocked(other.user.email, self.user.email))
    ) {
      throw new ForbiddenException('No podés agregar a este jugador.');
    }
    return { self, other };
  }

  /** `email` es para el usuario del token: los tokens viejos traen un id que ya
   * no existe (mismo criterio que JwtStrategy). */
  private async player(id: string, email?: string): Promise<Player | null> {
    const user = await this.prisma.user.findFirst({
      where: email ? { OR: [{ id }, { email }], archived: false } : { id, archived: false },
    });
    if (!user) return null;
    const profile = await this.prisma.profile.findUnique({
      where: { id: user.profileId },
    });
    return profile ? { user, profile } : null;
  }

  private async hasBlocked(owner: string, target: string): Promise<boolean> {
    const row = await this.prisma.userData.findUnique({
      where: { email_kind: { email: owner.trim().toLowerCase(), kind: 'blocked' } },
    });
    return (
      Array.isArray(row?.data) && row.data.includes(target.trim().toLowerCase())
    );
  }

  private link(ownerEmail: string, friendEmail: string) {
    return this.prisma.friend.findFirst({
      where: { ownerEmail, friendEmail, archived: false },
    });
  }

  private async addOnce(ownerEmail: string, friend: Player) {
    return (
      (await this.link(ownerEmail, friend.user.email)) ??
      (await this.prisma.friend.create({
        data: {
          ownerEmail,
          friendHandle: friend.profile.handle,
          friendName: friend.profile.name,
          friendEmail: friend.user.email,
        },
      }))
    );
  }

  async remove(ownerEmail: string, pageId: string): Promise<void> {
    await this.prisma.friend.updateMany({
      // Con el dueño: si no, cualquiera podría borrar amistades ajenas.
      where: { id: pageId, ownerEmail },
      data: { archived: true },
    });
  }
}

@Controller('friends')
@UseGuards(JwtAuthGuard)
class FriendsController {
  constructor(private readonly friends: FriendsService) {}

  @Get()
  list(@CurrentUser() user: AuthUser) {
    return this.friends.list(user.email);
  }

  @Post()
  add(@CurrentUser() user: AuthUser, @Body() dto: AddFriendDto) {
    return this.friends.add(user.email, dto);
  }

  /** Link para el QR del usuario. */
  @Get('invite')
  invite(@CurrentUser() user: AuthUser) {
    return this.friends.createInvite(user);
  }

  @Get('invite/:token')
  inviteInfo(@CurrentUser() user: AuthUser, @Param('token') token: string) {
    return this.friends.inviteInfo(user, token);
  }

  @Post('invite/accept')
  @HttpCode(200)
  acceptInvite(@CurrentUser() user: AuthUser, @Body() dto: AcceptInviteDto) {
    return this.friends.acceptInvite(user, dto.token);
  }

  @Delete(':pageId')
  async remove(@CurrentUser() user: AuthUser, @Param('pageId') pageId: string) {
    await this.friends.remove(user.email, pageId);
    return { ok: true };
  }
}

/** Lo que abre la cámara del celu al escanear el QR (sin login). */
@Controller()
class InviteLinkController {
  /** Con la app instalada Android la abre directo y esto ni se llama; si se
   * llega acá es que no la tiene: a la tienda. */
  @Get('amigo/:token')
  @Header('Cache-Control', 'no-store')
  @Redirect(PLAY_URL, 302)
  open(): void {}

  /** Le confirma a Android que la app es dueña de los links `/amigo/`. */
  @Get('.well-known/assetlinks.json')
  assetLinks() {
    return [
      {
        relation: ['delegate_permission/common.handle_all_urls'],
        target: {
          namespace: 'android_app',
          package_name: APP_PACKAGE,
          sha256_cert_fingerprints: APP_CERTS,
        },
      },
    ];
  }
}

@Module({
  controllers: [FriendsController, InviteLinkController],
  providers: [FriendsService],
})
export class FriendsModule {}
