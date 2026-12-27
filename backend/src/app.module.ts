import { Module } from '@nestjs/common';
import { ConfigModule } from '@nestjs/config';
import { AuthModule } from './auth/auth.module';
import { ClansModule } from './clans/clans.module';
import { CourtsModule } from './courts/courts.module';
import { HealthModule } from './health/health.module';
import { FriendsModule } from './friends/friends.module';
import { GeoModule } from './geo/geo.module';
import { MatchesModule } from './matches/matches.module';
import { NewsModule } from './news/news.module';
import { ScoresModule } from './scores/scores.module';
import { PostsModule } from './posts/posts.module';
import { PrismaModule } from './prisma/prisma.module';
import { PickupsModule } from './pickups/pickups.module';
import { ProfilesModule } from './profiles/profiles.module';
import { RankingsModule } from './rankings/rankings.module';
import { SyncModule } from './sync/sync.module';
import { TestingModule } from './testing/testing.module';
import { UploadsModule } from './uploads/uploads.module';

@Module({
  imports: [
    ConfigModule.forRoot({ isGlobal: true }),
    PrismaModule,
    AuthModule,
    ProfilesModule,
    CourtsModule,
    PostsModule,
    PickupsModule,
    FriendsModule,
    GeoModule,
    NewsModule,
    ScoresModule,
    MatchesModule,
    SyncModule,
    ClansModule,
    RankingsModule,
    UploadsModule,
    HealthModule,
    TestingModule,
  ],
})
export class AppModule {}
