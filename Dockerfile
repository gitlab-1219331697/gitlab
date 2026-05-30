FROM eclipse-temurin:17-jdk-alpine AS build
WORKDIR /app
COPY .mvn/ .mvn/
COPY mvnw pom.xml ./
RUN ./mvnw dependency:go-offline -B
COPY src ./src
RUN ./mvnw package -DskipTests -B

FROM eclipse-temurin:17-jre-alpine
WORKDIR /app
COPY --from=build /app/target/hello-world-0.0.1-SNAPSHOT.jar app.jar

# 安装 curl 用于健康检查
RUN apk add --no-cache curl

EXPOSE 8080

# 支持通过 SPRING_PROFILES_ACTIVE 环境变量切换 fat/pat 环境
ENV SPRING_PROFILES_ACTIVE=dev
ENV JAVA_OPTS=""

ENTRYPOINT ["sh", "-c", "java ${JAVA_OPTS} -Dspring.profiles.active=${SPRING_PROFILES_ACTIVE} -jar app.jar"]
