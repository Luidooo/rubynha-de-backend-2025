FROM ruby:3.4-alpine

# Install dependencies
RUN apk add --no-cache build-base

# Set working directory
WORKDIR /app

# Copy Gemfile and install gems
COPY Gemfile Gemfile.lock ./
RUN bundle install --deployment --without development test

# Copy application code
COPY . .

# Expose port
EXPOSE 9999

# Run the application
CMD ["bundle", "exec", "rackup", "-p", "9999", "-o", "0.0.0.0"]